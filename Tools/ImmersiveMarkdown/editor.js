import {EditorView, Decoration, ViewPlugin, WidgetType, highlightSpecialChars, keymap, lineNumbers} from "@codemirror/view"
import {Compartment, EditorSelection, EditorState, Facet, Prec, StateEffect, StateField, Transaction} from "@codemirror/state"
import {foldService, foldKeymap, foldEffect, foldedRanges, unfoldEffect, ensureSyntaxTree, syntaxTree} from "@codemirror/language"
import {markdown} from "@codemirror/lang-markdown"
import {Tree} from "@lezer/common"
import {GFM} from "@lezer/markdown"
import {basicSetup} from "codemirror"
import {undo, redo} from "@codemirror/commands"
import katex from "katex"
import "katex/dist/katex.min.css"
import "katex/contrib/mhchem"
import "../../ATeaching/MarkdownAssets/markdown-content.js"
import "../../ATeaching/MarkdownAssets/markdown-shared.css"
import "./editor.css"
import {installScrollThumb} from "./scroll-thumb.js"
import {lastOrdinaryReuseInfo, ordinaryReuse, trackOrdinaryEdit} from "./ordinary-incremental.js"
import {perf, traceDispatch, flushPerfDiagnostics, exposePerfDiagnosticsForTesting} from "./perf-diagnostics.js"
import {walkLectureBlocks} from "./lecture-sections.js"
import {typingScroll} from "./typing-scroll.js"
import {createStructuredLecture} from "./structured-lecture.js"
import {createLessonInk} from "./lesson-ink.js"

const {fragment, mathAt, renderMathText, levelPrefixLabel, levelPrefixUsesOrdinal, nextNumberedPrefix} = window.markdownContent

let removeScrollThumb
import {classroomBackspace, classroomContinuationPrefix, classroomEnter, classroomLeft, classroomListPrefix, classroomMarker, classroomPlainMarker, continueOrdinal, hierarchyTab, normalizeClassroomParagraphs, normalizeTableParagraphs, pendingTableOpenerPattern, plainParagraphNormalization, protectClassroomHierarchy, tableBackspace, tableEnter, useComment, usePlainBody} from "./hierarchy.js"
import {parseKPTag, protectKnowledgePoints, resolveShortcutToken, setKnowledgePointLevel, stripKPTags} from "./kp-tags.js"
import {configureQuickInput, quickInput, finishQuickInputComposition} from "./quick-input.js"

const displayFormulaMaxBytes = 8192

function hasClosedDisplayFormula(cx, close) {
  const start = cx.absoluteLineEnd + 1
  if (start >= cx.to) return false
  const limit = Math.min(cx.to, start + displayFormulaMaxBytes)
  const chunk = cx.input.read(start, limit)
  let offset = 0
  while (offset <= chunk.length) {
    const nl = chunk.indexOf("\n", offset)
    const raw = nl < 0 ? chunk.slice(offset) : chunk.slice(offset, nl)
    const stripped = raw.replace(/^(?:[ \t]*>[ \t]?)+/, "").trim()
    if (stripped === close) return true
    if (/^#{1,6}(?:[ \t]|$)/.test(stripped) || stripped.startsWith("<!--")) return false
    if (nl < 0) break
    offset = nl + 1
  }
  return false
}

const formula = {
  defineNodes: ["InlineFormula", {name: "DisplayFormula", block: true}],
  parseInline: [{
    name: "InlineFormula",
    before: "Escape",
    parse(cx, next, pos) {
      if (next !== 36 && next !== 92) return -1
      const rest = cx.slice(pos, Math.min(cx.end, pos + 8192))
      const token = mathAt(rest)
      return token ? cx.addElement(cx.elt("InlineFormula", pos, pos + token.raw.length)) : -1
    }
  }],
  parseBlock: [{
    name: "DisplayFormula",
    before: "FencedCode",
    parse(cx, line) {
      const open = line.text.slice(line.pos).trim()
      const environment = /^\\begin\{(equation\*?|align\*?|alignat\*?|gather\*?|CD)\}$/.exec(open)
      if (open !== "$$" && open !== "\\[" && !environment) return false
      const close = environment ? "\\end{" + environment[1] + "}" : open === "$$" ? "$$" : "\\]"
      if (!hasClosedDisplayFormula(cx, close)) return false
      const from = cx.lineStart + line.pos
      let to = from + open.length
      while (cx.nextLine()) {
        to = cx.lineStart + line.text.length
        if (line.text.slice(line.pos).trim() === close) {
          cx.nextLine()
          break
        }
        if (to - from > displayFormulaMaxBytes) break
      }
      cx.addElement(cx.elt("DisplayFormula", from, to))
      return true
    }
  }]
}

function matchingHTMLTagEnd(source, name) {
  const tags = new RegExp(String.raw`</?${name}(?=[\s/>])(?:"[^"]*"|'[^']*'|[^'"<>])*>`, "gi")
  let depth = 0
  for (const tag of source.matchAll(tags)) {
    if (tag[0].startsWith("</")) depth--
    else if (!tag[0].endsWith("/>")) depth++
    if (depth === 0) return tag.index + tag[0].length
  }
  return 0
}

const htmlStyles = {
  u: "Underline", ins: "Underline", mark: "Highlight", b: "InlineHTMLStrong", strong: "InlineHTMLStrong",
  stong: "InlineHTMLStrong", i: "InlineHTMLEmphasis", em: "InlineHTMLEmphasis", code: "InlineHTMLCode",
  s: "InlineHTMLStrike", del: "InlineHTMLStrike", strike: "InlineHTMLStrike",
  sub: "InlineSubscript", sup: "InlineSuperscript", kbd: "InlineKeyboard", small: "InlineSmall"
}
const pairedTag = new RegExp("^<(" + Object.keys(htmlStyles).join("|") + ")>(.+?)</\\1>", "i")
const teachingInline = {
  defineNodes: ["Highlight", "Underline", "InlineHTMLStrong", "InlineHTMLEmphasis", "InlineHTMLCode", "InlineHTMLStrike", "WikiLink", "FootnoteReference", "TeachingMark", "TeachingImage", "TeachingBreak", "TeachingHTML", "InlineSubscript", "InlineSuperscript", "InlineKeyboard", "InlineSmall"],
  parseInline: [{
    name: "TeachingInline",
    before: "HTMLTag",
    parse(cx, next, pos) {
      if (next !== 60 && next !== 61 && next !== 91) return -1
      const rest = cx.slice(pos, Math.min(cx.end, pos + 4096))
      if (next === 60) {
        const lineBreak = /^<br(?:\s+[^<>]*)?\s*\/?>/i.exec(rest)
        if (lineBreak) return cx.addElement(cx.elt("TeachingBreak", pos, pos + lineBreak[0].length))
        const html = pairedTag.exec(rest)
        if (html) {
          const kind = htmlStyles[html[1].toLowerCase()]
          const from = pos + html[1].length + 2
          const to = from + html[2].length
          const end = pos + html[0].length
          return cx.addElement(cx.elt(kind, pos, end, [
            cx.elt("TeachingMark", pos, from),
            ...(kind === "InlineHTMLCode" || kind === "InlineKeyboard" ? [] : cx.parser.parseInline(html[2], from)),
            cx.elt("TeachingMark", to, end)
          ]))
        }
        const image = /^<img\b[^<>]+>/i.exec(rest)
        if (image) return cx.addElement(cx.elt("TeachingImage", pos, pos + image[0].length))
        const tag = /^<([a-z][a-z0-9-]*)(?:\s+(?:"[^"]*"|'[^']*'|[^"'<>])*)?\s*\/?>/i.exec(rest)
        if (tag) {
          const name = tag[1].toLowerCase()
          const voidTag = /^(area|col|hr|input|source|track|wbr)$/.test(name)
          const end = voidTag ? tag[0].length : matchingHTMLTagEnd(rest, name)
          if (end) {
            return cx.addElement(cx.elt("TeachingHTML", pos, pos + end))
          }
        }
      }
      const match = next === 61 ? /^(==)([^=\n]+)(==)/.exec(rest)
        : next === 91 ? /^(\[\[)([^\]\n]+)(\]\])/.exec(rest) ?? /^(\[\^)([^\]\n]+)(\])(?!:)/.exec(rest)
        : null
      if (!match) return -1
      const name = next === 61 ? "Highlight" : match[1] === "[[" ? "WikiLink" : "FootnoteReference"
      const end = pos + match[0].length
      return cx.addElement(cx.elt(name, pos, end, [
        cx.elt("TeachingMark", pos, pos + match[1].length),
        cx.elt("TeachingMark", end - match.at(-1).length, end)
      ]))
    }
  }]
}

const imageWidthSuffix = /^(?:\{\s*width\s*=[^}\n]*\})+/i

const protectImageLinks = EditorState.transactionFilter.of(tr => {
  if (!tr.docChanged || tr.isUserEvent("undo") || tr.isUserEvent("redo") || tr.annotation(Transaction.remote)) return tr
  const {doc} = tr.startState
  const changes = []
  let expanded = false
  let blocked = false
  tr.changes.iterChanges((from, to, _fromB, _toB, inserted) => {
    if (blocked) return
    const first = doc.lineAt(from), last = doc.lineAt(to)
    const text = doc.sliceString(first.from, last.to)
    if (text.includes("![") || /<img\b/i.test(text)) {
      const insertText = inserted.toString()
      const tree = ensureSyntaxTree(tr.startState, last.to, 8) ?? syntaxTree(tr.startState)
      tree.iterate({from: first.from, to: last.to, enter(node) {
        if (blocked) return false
        if (node.name === "Image" || node.name === "TeachingImage" || node.name === "HTMLBlock") {
          const baseEnd = node.name === "HTMLBlock"
            ? /^<img\b[^<>]*>/i.exec(doc.sliceString(node.from, Math.min(node.to, node.from + 8192)))?.[0].length
            : node.to - node.from
          if (!baseEnd) return
          const imageEnd = node.from + baseEnd
          const lineEnd = doc.lineAt(imageEnd).to
          const suffix = node.name === "Image" ? imageWidthSuffix.exec(doc.sliceString(imageEnd, lineEnd)) : null
          const tokenFrom = node.from
          const tokenTo = imageEnd + (suffix ? suffix[0].length : 0)
          if (to <= tokenFrom || from >= tokenTo) return
          if (suffix && from > imageEnd && to < tokenTo) {
            const suffixText = suffix[0]
            let offset = imageEnd
            let insideBrace = false
            for (const match of suffixText.matchAll(/\{\s*width\s*=[^}\n]*\}/gi)) {
              const braceFrom = offset + match.index
              const braceTo = braceFrom + match[0].length
              if (from > braceFrom && to < braceTo) {
                insideBrace = true
                break
              }
            }
            if (insideBrace) {
              if (/[{}\n]/.test(insertText)) blocked = true
              return false
            }
          }
          if (from === to) {
            blocked = true
            return false
          }
          const start = Math.min(from, tokenFrom), finish = Math.max(to, tokenTo)
          expanded ||= start !== from || finish !== to
          from = start
          to = finish
          return false
        }
      }})
    }
    if (blocked) return
    const previous = changes.at(-1)
    if (previous && previous.to > from) {
      previous.to = Math.max(previous.to, to)
      previous.insert += inserted.toString()
    } else {
      changes.push({from, to, insert: inserted.toString()})
    }
  })
  if (blocked) return []
  if (!expanded) return tr
  const changeSet = tr.startState.changes(changes)
  const selection = tr.newSelection.map(tr.changes.invert(doc)).map(changeSet)
  return {changes: changeSet, selection, effects: tr.effects, annotations: tr.annotation(Transaction.userEvent)
    ? Transaction.userEvent.of(tr.annotation(Transaction.userEvent)) : [], scrollIntoView: tr.scrollIntoView}
})

const updateSearch = StateEffect.define()
const refreshPreviewDecorations = StateEffect.define()
let highlightedLevels = new Set()
let levelPrefixes = []
const prefixWidths = new Map()
const setProtectedH3Rows = StateEffect.define()
const offsetsForProtectedH3Rows = (doc, rows) =>
  new Set(rows.filter(row => Number.isInteger(row) && row >= 1 && row <= doc.lines).map(row => doc.line(row).from))
const protectedH3Offsets = StateField.define({
  create: () => new Set(),
  update(offsets, tr) {
    const rows = tr.effects.find(effect => effect.is(setProtectedH3Rows))?.value
    if (rows) return offsetsForProtectedH3Rows(tr.newDoc, rows)
    return tr.docChanged ? new Set([...offsets].map(offset => tr.changes.mapPos(offset, 1))) : offsets
  }
})
const isProtectedH3 = (state, row) => state.field(protectedH3Offsets, false)?.has(state.doc.line(row).from) ?? false
const hasKPTag = (state, row) => {
  if (!state || row < 1 || row > state.doc.lines) return false
  const text = state.doc.line(row).text
  return text.includes("<!--") && parseKPTag(text) !== null
}
const isProtectedDeletionRow = (state, row) => isProtectedH3(state, row) || hasKPTag(state, row)

let lastKPBadgeDiagKey = ""
let protectedFocusState = {
  row: 0, h3: false, kp: "-", kind: "",
  enteredBody: "", enteredText: "",
  isEmpty: false, alertOpen: false, suppressingLeave: false
}
let lastHostEmptyKey = ""

function clipDiagText(text, maxLen = 96) {
  const s = text.length > maxLen ? text.slice(0, maxLen) + "…" : text
  return JSON.stringify(s)
}

function inspectProtectedLine(state, row) {
  if (!state || row < 1 || row > state.doc.lines) return null
  const line = state.doc.line(row)
  const h3 = isProtectedH3(state, row)
  const kp = line.text.includes("<!--") ? parseKPTag(line.text) : null
  const prefix = classroomMarker(state, line)
  const prefixLen = prefix ? prefix.length : 0
  const kpFrom = kp ? kp.from : -1
  const visualEnd = kp ? kp.from : line.text.length
  const bodyEnd = kp ? Math.max(prefixLen, kp.from) : line.text.length
  const body = line.text.slice(Math.min(prefixLen, bodyEnd), bodyEnd)
  return {
    row,
    h3,
    kp: kp ? `L${kp.level}` : "-",
    kind: h3 ? "h3" : (kp ? "kp" : ""),
    isProtected: h3 || Boolean(kp),
    prefixLen,
    kpFrom,
    visualEnd,
    overlap: kp ? kp.from < prefixLen : false,
    body,
    bodyLen: body.trim().length,
    emptyBody: body.trim().length === 0,
    text: line.text
  }
}

function sendProtectedDiag(event, detail) {
  send({kind: "protectedDiag", epoch, event, detail})
}

function syncProtectedEmptyHostState() {
  const active = protectedFocusState.isEmpty && protectedFocusState.row > 0 && Boolean(protectedFocusState.enteredText)
  const key = active ? `${protectedFocusState.row}|${protectedFocusState.kind}|${protectedFocusState.enteredText}` : "none"
  if (key === lastHostEmptyKey) return
  lastHostEmptyKey = key
  send({
    kind: "protectedEmptyState",
    epoch,
    isEmpty: active,
    row: active ? protectedFocusState.row : 0,
    nodeKind: active ? protectedFocusState.kind : "",
    enteredText: active ? protectedFocusState.enteredText : ""
  })
}

function notifyProtectedDeletionBlocked(row = 0) {
  const state = editor?.state
  const resolvedRow = row || (state ? state.doc.lineAt(Math.max(0, Math.min(state.selection.main.head, state.doc.length))).number : 0)
  const info = state && resolvedRow ? inspectProtectedLine(state, resolvedRow) : null
  const isKPOnly = info ? (!info.h3 && info.kp !== "-") : false
  sendProtectedDiag("deleteBlocked",
    `kind=${isKPOnly ? "kp" : "h3"} row=${resolvedRow} h3=${info?.h3 ? 1 : 0} kp=${info?.kp ?? "-"} text=${clipDiagText(info?.text ?? "")}`)
  send({kind: isKPOnly ? "protectedKPBackspaceBlocked" : "protectedH3BackspaceBlocked", epoch})
}

function focusProtectedRow(view, row) {
  if (!view || row < 1 || row > view.state.doc.lines) return
  const line = view.state.doc.line(row)
  const info = inspectProtectedLine(view.state, row)
  const caret = line.from + (info ? Math.min(info.prefixLen, info.visualEnd) : 0)
  protectedFocusState.suppressingLeave = true
  try {
    view.dispatch({
      selection: EditorSelection.cursor(caret),
      userEvent: "select.protected.lock",
      scrollIntoView: true
    })
    view.focus()
  } finally {
    protectedFocusState.suppressingLeave = false
  }
}

function triggerProtectedEmptyAlert(view, row, kind) {
  if (!view || row < 1 || row > view.state.doc.lines) return
  const alreadyOpen = protectedFocusState.alertOpen
  protectedFocusState.alertOpen = true
  protectedFocusState.isEmpty = true
  syncProtectedEmptyHostState()
  focusProtectedRow(view, row)
  if (alreadyOpen) return
  sendProtectedDiag("emptyBlocked",
    `kind=${kind} row=${row} enteredBody=${clipDiagText(protectedFocusState.enteredBody, 48)}`)
  send({
    kind: "protectedEmptyBlocked",
    epoch,
    row,
    nodeKind: kind,
    enteredBody: protectedFocusState.enteredBody,
    enteredText: protectedFocusState.enteredText
  })
}

function restoreProtectedEmptyRow(view, reason) {
  if (!view) return false
  const {row, enteredText, kind} = protectedFocusState
  if (!enteredText || row < 1 || row > view.state.doc.lines) {
    protectedFocusState.isEmpty = false
    protectedFocusState.alertOpen = false
    syncProtectedEmptyHostState()
    return false
  }
  const info = inspectProtectedLine(view.state, row)
  if (!info?.isProtected || !info.emptyBody) {
    protectedFocusState.isEmpty = false
    protectedFocusState.alertOpen = false
    syncProtectedEmptyHostState()
    return false
  }
  const line = view.state.doc.line(row)
  const restoredKP = enteredText.includes("<!--") ? parseKPTag(enteredText) : null
  const caretOffset = restoredKP ? restoredKP.from : enteredText.length
  protectedFocusState.suppressingLeave = true
  try {
    view.dispatch({
      changes: {from: line.from, to: line.to, insert: enteredText},
      selection: EditorSelection.cursor(line.from + caretOffset),
      userEvent: "input.protected.restore",
      scrollIntoView: false
    })
  } finally {
    protectedFocusState.suppressingLeave = false
  }
  protectedFocusState.isEmpty = false
  protectedFocusState.alertOpen = false
  syncProtectedEmptyHostState()
  sendProtectedDiag("emptyRestored",
    `reason=${reason} kind=${kind} row=${row} text=${clipDiagText(enteredText)}`)
  return true
}

const protectedDiagExtension = [
  EditorView.updateListener.of(update => {
    if (!classroomHierarchy || protectedFocusState.suppressingLeave) return
    const {startState, state, view} = update
    const prevHead = startState.selection.main.head
    const curHead = state.selection.main.head
    const prevLine = startState.doc.lineAt(Math.max(0, Math.min(prevHead, startState.doc.length)))
    const curLine = state.doc.lineAt(Math.max(0, Math.min(curHead, state.doc.length)))
    const prevCol = prevHead - prevLine.from
    const curCol = curHead - curLine.from
    const prevInfo = inspectProtectedLine(startState, prevLine.number)
    const curInfo = inspectProtectedLine(state, curLine.number)

    if (update.docChanged) {
      const userEvent = update.transactions.map(tr => tr.annotation(Transaction.userEvent)).filter(Boolean).join("+") || "edit"
      const composing = view.composing ? 1 : 0
      if (prevInfo?.isProtected || curInfo?.isProtected) {
        const mappedPrevRow = startState.doc.lines >= prevLine.number
          ? state.doc.lineAt(Math.max(0, Math.min(update.changes.mapPos(prevLine.from, 1), state.doc.length))).number
          : curLine.number
        const targetAfter = mappedPrevRow === curLine.number ? curInfo : inspectProtectedLine(state, mappedPrevRow)
        const a = prevInfo
        const b = targetAfter ?? curInfo
        sendProtectedDiag("edit",
          `ev=${userEvent} comp=${composing} row=${a.row}->${b.row} h3=${a.h3 ? 1 : 0}->${b.h3 ? 1 : 0} kp=${a.kp}->${b.kp}` +
          ` col=${prevCol}->${curCol} pfx=${a.prefixLen}->${b.prefixLen} kpFrom=${a.kpFrom}->${b.kpFrom}` +
          ` vEnd=${a.visualEnd}->${b.visualEnd} bodyLen=${a.bodyLen}->${b.bodyLen}` +
          ` empty=${b.emptyBody ? 1 : 0} ovlp=${b.overlap ? 1 : 0}` +
          ` before=${clipDiagText(a.text)} after=${clipDiagText(b.text)}`)
      }
      if (curInfo?.isProtected) {
        if (protectedFocusState.row !== curLine.number || (!protectedFocusState.enteredText && !aEmpty(prevInfo))) {
          const snapshotSource = (prevInfo?.isProtected && prevInfo.row === curLine.number && !prevInfo.emptyBody)
            ? prevInfo : (!curInfo.emptyBody ? curInfo : null)
          protectedFocusState.row = curLine.number
          protectedFocusState.h3 = curInfo.h3
          protectedFocusState.kp = curInfo.kp
          protectedFocusState.kind = curInfo.kind
          if (snapshotSource) {
            protectedFocusState.enteredBody = snapshotSource.body
            protectedFocusState.enteredText = snapshotSource.text
          }
        } else {
          protectedFocusState.h3 = curInfo.h3
          protectedFocusState.kp = curInfo.kp
          protectedFocusState.kind = curInfo.kind
          if ((userEvent.includes("input.kp") || userEvent.includes("undo") || userEvent.includes("redo")) && !curInfo.emptyBody) {
            protectedFocusState.enteredBody = curInfo.body
            protectedFocusState.enteredText = curInfo.text
          }
        }
        protectedFocusState.isEmpty = curInfo.emptyBody
        if (!curInfo.emptyBody) protectedFocusState.alertOpen = false
        syncProtectedEmptyHostState()
      } else if (protectedFocusState.row === curLine.number) {
        protectedFocusState = {
          row: curLine.number, h3: false, kp: "-", kind: "",
          enteredBody: "", enteredText: "",
          isEmpty: false, alertOpen: false, suppressingLeave: false
        }
        syncProtectedEmptyHostState()
      }
    }

    if (prevLine.number !== curLine.number) {
      if (protectedFocusState.row === prevLine.number && (protectedFocusState.h3 || protectedFocusState.kp !== "-")) {
        const leaveRow = Math.min(prevLine.number, state.doc.lines)
        const leaveInfo = inspectProtectedLine(state, leaveRow)
        if (leaveInfo?.isProtected && leaveInfo.emptyBody && !update.docChanged) {
          sendProtectedDiag("focusLeaveBlocked",
            `fromRow=${prevLine.number} toRow=${curLine.number} kind=${leaveInfo.kind}` +
            ` enteredBody=${clipDiagText(protectedFocusState.enteredBody, 48)} text=${clipDiagText(leaveInfo.text)}`)
          queueMicrotask(() => {
            if (editor === view) triggerProtectedEmptyAlert(view, leaveRow, leaveInfo.kind)
          })
          return
        }
        sendProtectedDiag("focusLeave",
          `fromRow=${prevLine.number} toRow=${curLine.number} h3=${leaveInfo?.h3 ? 1 : 0} kp=${leaveInfo?.kp ?? "-"}` +
          ` empty=${leaveInfo?.emptyBody ? 1 : 0} enteredBody=${clipDiagText(protectedFocusState.enteredBody, 48)}` +
          ` leaveBody=${clipDiagText(leaveInfo?.body ?? "", 48)} text=${clipDiagText(leaveInfo?.text ?? "")}`)
      }
      if (curInfo?.isProtected) {
        protectedFocusState = {
          row: curLine.number,
          h3: curInfo.h3,
          kp: curInfo.kp,
          kind: curInfo.kind,
          enteredBody: curInfo.emptyBody ? "" : curInfo.body,
          enteredText: curInfo.emptyBody ? "" : curInfo.text,
          isEmpty: curInfo.emptyBody,
          alertOpen: false,
          suppressingLeave: false
        }
        syncProtectedEmptyHostState()
        sendProtectedDiag("focusEnter",
          `row=${curLine.number} h3=${curInfo.h3 ? 1 : 0} kp=${curInfo.kp} col=${curCol}` +
          ` pfx=${curInfo.prefixLen} kpFrom=${curInfo.kpFrom} empty=${curInfo.emptyBody ? 1 : 0}` +
          ` enteredBody=${clipDiagText(curInfo.body, 48)} text=${clipDiagText(curInfo.text)}`)
      } else {
        protectedFocusState = {
          row: curLine.number, h3: false, kp: "-", kind: "",
          enteredBody: "", enteredText: "",
          isEmpty: false, alertOpen: false, suppressingLeave: false
        }
        syncProtectedEmptyHostState()
      }
    } else if (update.selectionSet && !update.docChanged && curInfo?.isProtected) {
      if (protectedFocusState.row !== curLine.number) {
        protectedFocusState = {
          row: curLine.number,
          h3: curInfo.h3,
          kp: curInfo.kp,
          kind: curInfo.kind,
          enteredBody: curInfo.emptyBody ? "" : curInfo.body,
          enteredText: curInfo.emptyBody ? "" : curInfo.text,
          isEmpty: curInfo.emptyBody,
          alertOpen: false,
          suppressingLeave: false
        }
        syncProtectedEmptyHostState()
      }
      if (curCol < curInfo.prefixLen || curInfo.overlap || curInfo.emptyBody) {
        sendProtectedDiag("selAnomaly",
          `row=${curLine.number} h3=${curInfo.h3 ? 1 : 0} kp=${curInfo.kp} col=${prevCol}->${curCol}` +
          ` pfx=${curInfo.prefixLen} kpFrom=${curInfo.kpFrom} vEnd=${curInfo.visualEnd}` +
          ` empty=${curInfo.emptyBody ? 1 : 0} ovlp=${curInfo.overlap ? 1 : 0} text=${clipDiagText(curInfo.text)}`)
      }
    }
  }),
  EditorView.domEventObservers({
    blur(_event, view) {
      if (!classroomHierarchy) return
      const curLine = view.state.doc.lineAt(view.state.selection.main.head)
      const info = inspectProtectedLine(view.state, curLine.number)
      if (!info?.isProtected) return
      sendProtectedDiag("editorBlur",
        `row=${curLine.number} h3=${info.h3 ? 1 : 0} kp=${info.kp} comp=${view.composing ? 1 : 0}` +
        ` empty=${info.emptyBody ? 1 : 0} alertOpen=${protectedFocusState.alertOpen ? 1 : 0}` +
        ` enteredBody=${clipDiagText(protectedFocusState.enteredBody, 48)}` +
        ` curBody=${clipDiagText(info.body, 48)} text=${clipDiagText(info.text)}`)
      if (info.emptyBody && !protectedFocusState.alertOpen && protectedFocusState.enteredText) {
        restoreProtectedEmptyRow(view, "blur")
      }
    }
  })
]

function aEmpty(info) {
  return !info || info.emptyBody
}
const protectedTableHeaderOffsets = StateField.define({
  create: () => [],
  update(offsets, tr) {
    return tr.docChanged ? offsets.map(offset => tr.changes.mapPos(offset, 1)) : offsets
  }
})
const isProtectedTableHeader = (state, row) =>
  state.field(protectedTableHeaderOffsets, false)?.includes(state.doc.line(row).from) ?? false
const singleListTableProtection = EditorState.transactionFilter.of(tr => {
  if (tr.effects.some(effect => effect.is(foldEffect))) return []
  if (!tr.docChanged || tr.annotation(Transaction.remote)) return tr
  const offsets = tr.startState.field(protectedTableHeaderOffsets, false)
  if (!offsets) return tr
  const doc = tr.startState.doc
  const spans = offsets.map(pos => {
    const line = doc.lineAt(pos)
    return {from: line.from, to: line.to, endWithNewline: Math.min(doc.length, line.to + 1)}
  })
  let blocked = false
  tr.changes.iterChangedRanges((fromA, toA) => {
    if (blocked) return
    for (const span of spans) {
      if (fromA < toA) {
        if ((fromA < span.endWithNewline && toA > span.from) ||
            (span.from > 0 && fromA < span.from && toA > span.from - 1)) {
          blocked = true
          return
        }
      } else if (fromA >= span.from && fromA <= span.to) {
        blocked = true
        return
      }
    }
  })
  if (blocked) return []

  const skipPlainGuard = tr.isUserEvent("undo") || tr.isUserEvent("redo") ||
    tr.isUserEvent("input.hierarchy") || tr.isUserEvent("input.classroom.normalize") ||
    tr.isUserEvent("delete.classroom.line") || tr.isUserEvent("input.type.compose")
  const mappedHeaders = new Set(offsets.map(pos => tr.changes.mapPos(pos, 1)))
  if (!skipPlainGuard) {
    tr.changes.iterChanges((fromA, toA, fromB, _toB, inserted) => {
      if (blocked || inserted.length > 0 || fromA >= toA) return
      const startLine = doc.lineAt(fromA)
      if (doc.lineAt(toA).number !== startLine.number) return
      const oldPrefix = classroomMarker(tr.startState, startLine)
      if (!oldPrefix || fromA >= startLine.from + oldPrefix.length) return
      const newLine = tr.newDoc.lineAt(fromB)
      if (mappedHeaders.has(newLine.from) || !newLine.text.trim()) return
      if (!classroomMarker(tr.state, newLine)) blocked = true
    })
    if (blocked) return []
  }

  const changes = new Map()
  const changedRanges = []
  tr.changes.iterChangedRanges((_from, _to, start, end) => {
    const {newDoc} = tr
    const from = newDoc.lineAt(start).from
    const to = newDoc.lineAt(end).to
    changedRanges.push({from, to})
    const tree = ensureSyntaxTree(tr.state, to, 16) ?? syntaxTree(tr.state)
    tree.iterate({from, to, enter(node) {
      if (!/^(?:ATX|Setext)Heading[12]$/.test(node.name)) return
      if (mappedHeaders.has(newDoc.lineAt(node.from).from)) return false
      if (node.name.startsWith("ATX")) {
        const mark = node.node.getChild("HeaderMark")
        if (mark && /[ \t]/.test(newDoc.sliceString(mark.to, mark.to + 1))) {
          changes.set(node.from, {from: mark.from, to: mark.to, insert: "###"})
        }
      } else {
        const underline = newDoc.lineAt(node.to)
        const title = newDoc.sliceString(node.from, underline.from)
          .trim().split("\n").map(line => line.trim()).join(" ").replace(/(\s)(#+)$/, "$1\\$2")
        changes.set(node.from, {from: node.from, to: node.to, insert: "### " + title})
      }
      return false
    }})
  })
  if (!skipPlainGuard && changedRanges.length) {
    const allowPending = tr.isUserEvent("input.type") && !tr.isUserEvent("input.paste") && !tr.isUserEvent("input.drop")
    const plainChanges = plainParagraphNormalization(tr.state, changedRanges, {
      allowPending,
      pendingPattern: pendingTableOpenerPattern,
      protectedOffsets: mappedHeaders
    })
    for (const change of plainChanges) {
      if (!changes.has(change.from)) changes.set(change.from, change)
    }
  }
  if (!changes.size) return tr
  const normalization = tr.state.changes([...changes.values()].sort((a, b) => a.from - b.from))
  return tr.startState.update({
    changes: tr.changes.compose(normalization),
    selection: tr.newSelection.map(normalization, 1),
    annotations: tr.annotations,
    effects: StateEffect.mapEffects(tr.effects, normalization),
    scrollIntoView: tr.scrollIntoView,
    filter: false
  })
})
const singleListTableHeaderOffsets = doc => {
  const offsets = []
  for (let i = 1; i <= doc.lines; i++) {
    const line = doc.line(i)
    if (line.text.startsWith("## ")) offsets.push(line.from)
  }
  return offsets
}
const deleteClassroomLine = view => classroomBackspace(
  view, isProtectedDeletionRow, row => notifyProtectedDeletionBlocked(row)
)
const deleteTableLine = view => tableBackspace(view, isProtectedTableHeader)
let classroomHierarchy = false
let singleListTableActive = false
let lectureDecorationLevels = new Map()
let markdownShortcuts = {plain: "r", continue: "t", comment: "y", kp0: "0", kp1: "1", kp2: "2", kp3: "3", kp4: "4", kpClear: "backspace"}
let kpShowInEditor = true
let kpLabels = ["0级", "1级", "2级", "3级", "4级"]
let kpPopover = null

function closeKPPopover() {
  if (!kpPopover) return
  kpPopover.cleanup()
  kpPopover = null
}

function openKPPopover(anchorEl, view, currentLevel) {
  closeKPPopover()
  if (!editor || lessonInk.blocksEditing()) return
  const mosaic = view.state.facet(mosaicSource)
  const localPos = view.posAtDOM(anchorEl)
  const docPos = Math.max(0, Math.min((mosaic?.from() ?? 0) + localPos, editor.state.doc.length))
  const rowNumber = editor.state.doc.lineAt(docPos).number
  const pop = document.createElement("div")
  pop.className = "md-kp-popover"
  pop.setAttribute("role", "menu")
  for (let level = 0; level <= 4; level++) {
    const btn = document.createElement("button")
    btn.type = "button"
    btn.className = "md-kp-popover-item md-kp-l" + level + (level === currentLevel ? " is-active" : "")
    btn.textContent = kpLabels[level] || (level + "级")
    btn.addEventListener("pointerdown", e => { e.preventDefault(); e.stopPropagation() })
    btn.addEventListener("click", e => {
      e.preventDefault()
      e.stopPropagation()
      closeKPPopover()
      setKnowledgePointLevel(editor, level, {lineNumber: rowNumber, toggle: false})
    })
    pop.append(btn)
  }
  const clearBtn = document.createElement("button")
  clearBtn.type = "button"
  clearBtn.className = "md-kp-popover-item md-kp-popover-clear"
  clearBtn.textContent = "清除"
  clearBtn.addEventListener("pointerdown", e => { e.preventDefault(); e.stopPropagation() })
  clearBtn.addEventListener("click", e => {
    e.preventDefault()
    e.stopPropagation()
    closeKPPopover()
    setKnowledgePointLevel(editor, -1, {lineNumber: rowNumber, toggle: false})
  })
  pop.append(clearBtn)
  document.body.append(pop)
  const rect = anchorEl.getBoundingClientRect()
  const popRect = pop.getBoundingClientRect()
  const left = Math.max(8, Math.min(window.innerWidth - popRect.width - 8, rect.left))
  const top = rect.bottom + popRect.height + 10 <= window.innerHeight
    ? rect.bottom + 4 : Math.max(8, rect.top - popRect.height - 4)
  pop.style.left = left + "px"
  pop.style.top = top + "px"
  const onOutside = event => {
    if (!pop.contains(event.target)) closeKPPopover()
  }
  const onKey = event => {
    if (event.key === "Escape") { event.preventDefault(); closeKPPopover() }
  }
  const onScroll = () => closeKPPopover()
  document.addEventListener("pointerdown", onOutside, true)
  document.addEventListener("keydown", onKey, true)
  window.addEventListener("scroll", onScroll, true)
  kpPopover = {
    cleanup() {
      pop.remove()
      document.removeEventListener("pointerdown", onOutside, true)
      document.removeEventListener("keydown", onKey, true)
      window.removeEventListener("scroll", onScroll, true)
    }
  }
}

class KnowledgePointBadgeWidget extends WidgetType {
  constructor(level, label, uuid) {
    super()
    this.level = level
    this.label = label
    this.uuid = uuid
  }
  eq(other) {
    return this.level === other.level && this.label === other.label && this.uuid === other.uuid
  }
  toDOM(view) {
    const badge = document.createElement("span")
    badge.className = "md-kp-badge md-kp-l" + this.level
    badge.dataset.kpLevel = String(this.level)
    badge.textContent = this.label
    badge.title = "点击切换或清除知识点级别"
    badge.setAttribute("contenteditable", "false")
    badge.addEventListener("pointerdown", event => {
      if (event.button !== 0) return
      event.preventDefault()
      event.stopPropagation()
      openKPPopover(badge, view, this.level)
    })
    return badge
  }
  ignoreEvent() { return true }
}

function handleKnowledgePointShortcut(event, view, isMosaic = false) {
  if (!classroomHierarchy || !event.metaKey || !event.altKey || event.ctrlKey || event.shiftKey || event.isComposing) {
    return false
  }
  const run = level => {
    event.preventDefault()
    event.stopPropagation()
    if (isMosaic) {
      return structuredLecture.run(view, root => setKnowledgePointLevel(root, level))
    }
    return setKnowledgePointLevel(view, level)
  }
  const token = resolveShortcutToken(event)
  if (!token) return false
  const clearKey = (markdownShortcuts.kpClear || "").toLowerCase()
  if (clearKey && clearKey !== "off" && (token === clearKey || (clearKey === "on" && token === "backspace"))) {
    return run(-1)
  }
  for (let level = 0; level <= 4; level++) {
    const key = (markdownShortcuts["kp" + level] || "").toLowerCase()
    if (key && token === key) return run(level)
  }
  return false
}
const nativeSearch = StateField.define({
  create: () => Decoration.none,
  update(value, tr) {
    let result = value.map(tr.changes)
    for (const effect of tr.effects) if (effect.is(updateSearch)) {
      const [from, to] = effect.value
      result = from >= 0 && to > from && to <= tr.newDoc.length
        ? Decoration.set([Decoration.mark({class: "native-search"}).range(from, to)]) : Decoration.none
    }
    return result
  },
  provide: field => EditorView.decorations.from(field)
})

const formulaCache = new Map()

class FormulaWidget extends WidgetType {
  constructor(source) { super(); this.source = source }
  eq(other) { return this.source === other.source }
  toDOM(view) {
    const dom = document.createElement("span")
    dom.className = "formula"
    const source = this.source.trim()
    const token = mathAt(source)
    const latex = token?.latex ?? source.slice(2, -2).trim()
    if (source.length <= 8192) {
      try {
        let html = formulaCache.get(source)
        if (!html) {
          html = katex.renderToString(latex, {
            displayMode: token?.display ?? true,
            throwOnError: true, trust: false, maxExpand: 300, maxSize: 20
          })
          if (formulaCache.size >= 128) formulaCache.delete(formulaCache.keys().next().value)
          formulaCache.set(source, html)
        }
        dom.innerHTML = html
        dom.title = source
        dom.addEventListener("pointerdown", event => {
          if (event.button !== 0 || event.shiftKey) return
          const from = view.posAtDOM(dom)
          if (view.state.sliceDoc(from, from + this.source.length) !== this.source) return
          event.preventDefault()
          view.focus()
          const openingLength = /^(?:\$\$|\\[([])/.test(source) ? 2 : source.startsWith("$") ? 1 : 0
          view.dispatch({selection: {anchor: from + openingLength}})
        })
        return dom
      } catch {}
    }
    dom.textContent = source
    return dom
  }
  ignoreEvent() { return false }
}

let diagramURL
let diagramLibrary
let diagramID = 0
function loadDiagrams() {
  if (!diagramLibrary) diagramLibrary = new Promise((resolve, reject) => {
    if (!diagramURL) { reject(new Error("Missing diagram resource")); return }
    const script = document.createElement("script")
    script.src = diagramURL
    script.onload = () => {
      if (!window.mermaid) { reject(new Error("Missing diagram renderer")); return }
      window.mermaid.initialize({startOnLoad: false, securityLevel: "strict", suppressErrorRendering: true})
      resolve(window.mermaid)
    }
    script.onerror = reject
    document.head.append(script)
  })
  return diagramLibrary
}

class DiagramWidget extends WidgetType {
  constructor(source) { super(); this.source = source }
  eq(other) { return this.source === other.source }
  toDOM() {
    const dom = document.createElement("span")
    dom.className = "md-diagram"
    dom.textContent = "Mermaid"
    loadDiagrams().then(renderer => {
      if (!dom.isConnected) return null
      return renderer.render("immersive-diagram-" + ++diagramID, this.source)
    }).then(result => {
      if (result && dom.isConnected) dom.innerHTML = result.svg
    }).catch(() => { dom.textContent = this.source })
    return dom
  }
  ignoreEvent() { return false }
}

const imageSourceLengths = new WeakMap()

class ImageWidget extends WidgetType {
  constructor(src, alt, width, sourceLength) {
    super()
    this.src = src
    this.alt = alt
    this.width = width
    this.sourceLength = sourceLength
  }
  eq(other) {
    return this.src === other.src && this.alt === other.alt && this.width === other.width &&
      this.sourceLength === other.sourceLength
  }
  toDOM() {
    const image = document.createElement("img")
    image.className = "md-image"
    image.alt = this.alt
    image.draggable = false
    imageSourceLengths.set(image, this.sourceLength)
    if (this.width) image.width = this.width
    image.src = "ateaching-md-image://relative/?path=" + encodeURIComponent(this.src)
    return image
  }
  ignoreEvent() { return false }
}

class TaskWidget extends WidgetType {
  constructor(checked) { super(); this.checked = checked }
  eq(other) { return this.checked === other.checked }
  toDOM(view) {
    const box = document.createElement("input")
    box.type = "checkbox"
    box.checked = this.checked
    box.setAttribute("aria-label", "切换任务完成状态")
    box.addEventListener("change", () => {
      const from = view.posAtDOM(box)
      if (!/^\[[xX ]\]$/.test(view.state.sliceDoc(from, from + 3))) {
        box.checked = this.checked
        return
      }
      view.dispatch({changes: {from: from + 1, to: from + 2, insert: box.checked ? "x" : " "}})
    })
    return box
  }
}

class HTMLWidget extends WidgetType {
  constructor(source) { super(); this.source = source }
  eq(other) { return other.source === this.source }
  toDOM() {
    const preview = document.createElement("span")
    preview.className = "md-html-preview"
    preview.append(fragment(this.source, {
      imageURL: path => "ateaching-md-image://relative/?path=" + encodeURIComponent(path)
    }))
    renderMathText(preview, katex)
    if (!preview.hasChildNodes()) preview.textContent = this.source
    preview.addEventListener("click", event => {
      const link = event.target.closest?.("a[href], area[href]")
      if (!link) return
      const url = link.getAttribute("href")
      event.preventDefault()
      if (/^(?:https?:\/\/|mailto:|tel:)/i.test(url)) send({kind: "link", epoch, url})
      else if (url.startsWith("#")) document.getElementById(url.slice(1))?.scrollIntoView({block: "nearest"})
    })
    return preview
  }
  ignoreEvent() { return false }
}

class BreakWidget extends WidgetType {
  toDOM() { return document.createElement("br") }
}

class TextWidget extends WidgetType {
  constructor(text, className) { super(); this.text = text; this.className = className }
  eq(other) { return this.text === other.text && this.className === other.className }
  toDOM() {
    const span = document.createElement("span")
    span.className = this.className
    span.textContent = this.text
    return span
  }
  ignoreEvent() { return false }
}

class LevelPrefixWidget extends TextWidget {
  toDOM() {
    const span = super.toDOM()
    span.setAttribute("aria-hidden", "true")
    return span
  }
  ignoreEvent() { return true }
}

class ClassroomHeadingPrefixWidget extends LevelPrefixWidget {
  constructor(label) { super(label, "md-level-prefix md-heading-prefix md-classroom-heading-prefix") }

  toDOM() {
    const span = super.toDOM()
    const label = document.createElement("span")
    label.className = "md-heading-prefix-text"
    label.textContent = this.text
    span.replaceChildren(label)
    return span
  }
}

function listMarker(state, node) {
  const mark = state.sliceDoc(node.from, node.to)
  const list = node.parent?.parent
  if (list?.name === "OrderedList") return mark
  let depth = 0
  for (let parent = list?.parent; parent; parent = parent.parent) {
    if (parent.name === "BulletList" || parent.name === "OrderedList") depth++
  }
  return ["•", "◦", "▪"][depth % 3]
}

const entityCache = new Map()
function decodedEntity(source) {
  if (!entityCache.has(source)) {
    const element = document.createElement("textarea")
    // Lezer has already restricted the range to a single character reference.
    element.innerHTML = source
    if (entityCache.size >= 128) entityCache.delete(entityCache.keys().next().value)
    entityCache.set(source, element.value)
  }
  return entityCache.get(source)
}

class EmptyCellWidget extends WidgetType {
  toDOM() {
    const span = document.createElement("span")
    span.className = "md-table-cell md-empty-cell"
    span.setAttribute("aria-hidden", "true")
    return span
  }
}

const emptyCell = Decoration.widget({widget: new EmptyCellWidget(), side: -1})
const hidden = Decoration.replace({})
const markers = new Set(["HeaderMark", "EmphasisMark", "StrikethroughMark", "CodeMark", "LinkMark", "QuoteMark", "TeachingMark", "HardBreak"])
const spanStyles = {
  Emphasis: "md-emphasis", StrongEmphasis: "md-strong", Strikethrough: "md-strike",
  InlineCode: "md-code", Link: "md-link", Autolink: "md-link", URL: "md-link",
  CodeText: "md-code", TaskMarker: "md-task", Highlight: "md-highlight", Underline: "md-underline",
  InlineHTMLStrong: "md-strong", InlineHTMLEmphasis: "md-emphasis", InlineHTMLCode: "md-code",
  InlineHTMLStrike: "md-strike", InlineSubscript: "md-sub", InlineSuperscript: "md-sup",
  InlineKeyboard: "md-code", InlineSmall: "md-small", WikiLink: "md-link", FootnoteReference: "md-footnote"
}
const headingLevel = name => /^(?:ATX|Setext)Heading([1-6])$/.exec(name)?.[1] * 1 || 0
const mosaicSource = Facet.define({combine: values => values[0]})

const lectureSectionsCache = new WeakMap()

class LectureRegionWidget extends WidgetType {
  constructor(layers) {
    super()
    this.layers = layers
    this.key = JSON.stringify(layers)
  }
  eq(other) { return this.key === other.key }
  toDOM() {
    const overlay = document.createElement("span")
    overlay.className = "md-lecture-regions"
    overlay.setAttribute("aria-hidden", "true")
    for (const {level, tint, start, end, left, right} of this.layers) {
      const layer = document.createElement("span")
      layer.className = "md-lecture-region-layer" + (tint ? " md-lecture-region-tint" : "") +
        (start ? " md-lecture-region-start" : "") + (end ? " md-lecture-region-end" : "")
      layer.style.cssText = "inset-inline:" + left + " " + right +
        ";--region-accent:var(--lecture-accent-" + level + ",#738AA2)" +
        ";--region-fill:var(--lecture-tint-color-" + level + ",color-mix(in srgb,var(--ink) 8%,transparent))" +
        ";--region-gap:var(--lecture-spacing-" + level + ",0px)" +
        ";--region-radius:var(--lecture-tint-radius-" + level + ",0px)" +
        ";--region-border:var(--lecture-tint-border-width-" + level + ",0px)" +
        ";--region-border-color:var(--lecture-tint-border-color-" + level + ",transparent)"
      overlay.append(layer)
    }
    return overlay
  }
}

function lectureRegionEnd(sections, index, endLevel) {
  const section = sections[index]
  if (!endLevel) return section.to
  for (let i = index + 1; i < sections.length && sections[i].from < section.to; i++) {
    if (sections[i].level > endLevel) return sections[i].from
  }
  return section.to
}

const lectureSectionsByDoc = new WeakMap()
function computeLectureSections(tree, doc) {
  const sections = []
  const headings = []
  walkLectureBlocks(tree, (name, from, to, ancestors) => {
    const level = headingLevel(name)
    if (level) {
      const section = {from, to, headTo: to, level}
      if (ancestors[ancestors.length - 1] === "Document") {
        while (headings.length && headings.at(-1).level >= level) headings.pop().to = from
        headings.push(section)
      }
      sections.push(section)
      return true
    }
    if (name === "ListItem") {
      let depth = 0
      for (const parent of ancestors) {
        if (parent === "BulletList" || parent === "OrderedList") depth++
      }
      const prefix = classroomListPrefix(doc.lineAt(from).text)
      sections.push({from, to, level: 6 + (prefix?.depth ?? Math.min(5, depth))})
    } else if (name === "Blockquote") {
      sections.push({from, to, level: 12})
    }
    return false
  })
  for (const section of headings) section.to = doc.length
  return sections
}

function lectureSections(tree, doc) {
  const cachedDoc = lectureSectionsByDoc.get(doc)
  if (cachedDoc) return cachedDoc
  let sections = lectureSectionsCache.get(tree)
  if (!sections) {
    sections = computeLectureSections(tree, doc)
    lectureSectionsCache.set(tree, sections)
  }
  lectureSectionsByDoc.set(doc, sections)
  return sections
}

let lectureLayoutCache
function lectureLayoutSections(source) {
  const tree = syntaxTree(source)
  if (lectureLayoutCache?.tree === tree && lectureLayoutCache.doc === source.doc &&
      lectureLayoutCache.levels === lectureDecorationLevels) return lectureLayoutCache
  return perf.measure("lectureLayout", () => {
    const sections = perf.measure("lectureSections", () => lectureSections(tree, source.doc))
    const layoutSections = []
    const enclosing = []
    for (const [index, section] of sections.entries()) {
      const layout = lectureDecorationLevels.get(section.level)
      if (!layout) continue
      while (enclosing.length && enclosing.at(-1).to <= section.from) enclosing.pop()
      const to = Math.min(lectureRegionEnd(sections, index, layout.endLevel), enclosing.at(-1)?.to ?? Infinity)
      let regionFrom = section.from
      if (layout.region && layout.start === "next") {
        const headLine = source.doc.lineAt(Math.min(section.headTo ?? section.from, source.doc.length))
        let nextRow = headLine.number + 1
        while (nextRow <= source.doc.lines && source.doc.line(nextRow).from < to &&
               !source.doc.line(nextRow).text.trim()) {
          nextRow++
        }
        regionFrom = nextRow <= source.doc.lines ? source.doc.line(nextRow).from : to
      }
      if (layout.rule) layoutSections.push({from: section.from, to: section.from, level: section.level, rule: true})
      if (layout.region && to > regionFrom) {
        const bounded = {from: regionFrom, to, level: section.level, region: true}
        layoutSections.push(bounded)
        enclosing.push(bounded)
      }
    }
    layoutSections.sort((a, b) => a.from - b.from)
    let latestEnd = -1
    const ends = layoutSections.map(section => latestEnd = Math.max(latestEnd, section.to))
    lectureLayoutCache = {tree, doc: source.doc, levels: lectureDecorationLevels, sections: layoutSections, ends}
    return lectureLayoutCache
  })
}

// 单行内容编辑不改变块级结构时无需重建；其它改动先把已缓存分区位置映射到新文档，
// 再在输入停顿后异步重建一次权威分区，打字的同步路径始终只做映射。
function lectureEditStructural(update) {
  const oldDoc = update.startState.doc
  let count = 0, safe = true
  update.changes.iterChanges((fromA, toA, _fromB, _toB, inserted) => {
    if (!safe) return
    count++
    if (count > 1 || inserted.length > 128 || toA - fromA > 256) { safe = false; return }
    const ins = inserted.toString()
    const removed = fromA < toA ? oldDoc.sliceString(fromA, toA) : ""
    if (/[\r\n]/.test(ins) || /[\r\n]/.test(removed)) { safe = false; return }
    const line = oldDoc.lineAt(fromA)
    if (toA > line.to) { safe = false; return }
    const marker = /^[ \t]*(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)?/.exec(line.text)[0].length
    const safeStart = Math.max(/^[ \t]*/.exec(line.text)[0].length, marker)
    if (fromA < line.from + safeStart) { safe = false; return }
    if (ins && (/^[#>|]/.test(ins) || /^[-*+]\s/.test(ins) || /^\d{1,9}[.)]\s/.test(ins))) safe = false
  })
  return !(safe && count === 1)
}

let lectureRebuildTimer = 0
let lectureNeedsRebuild = false
function shiftLectureCaches(update) {
  if (!update.docChanged) return false
  const structural = lectureEditStructural(update)
  const oldDoc = update.startState.doc
  const newDoc = update.state.doc
  const changes = update.changes
  if (lectureLayoutCache && lectureLayoutCache.doc === oldDoc &&
      lectureLayoutCache.levels === lectureDecorationLevels) {
    const mapped = lectureLayoutCache.sections.map(section => ({
      ...section,
      from: changes.mapPos(section.from, -1),
      to: changes.mapPos(section.to, 1)
    }))
    let latestEnd = -1
    const ends = mapped.map(section => latestEnd = Math.max(latestEnd, section.to))
    lectureLayoutCache = {
      tree: syntaxTree(update.state), doc: newDoc, levels: lectureDecorationLevels,
      sections: mapped, ends
    }
  }
  return structural
}

function scheduleLectureRebuild(view, state) {
  if (!lectureDecorationLevels.size) return
  lectureNeedsRebuild = true
  if (lectureRebuildTimer) clearTimeout(lectureRebuildTimer)
  const doc = state.doc
  lectureRebuildTimer = setTimeout(() => {
    lectureRebuildTimer = 0
    const target = editor
    if (!lectureNeedsRebuild || !target || target.state.doc !== doc) return
    perf.measureExternal("lectureRebuild", () => {
      const tree = syntaxTree(target.state)
      const sections = computeLectureSections(tree, target.state.doc)
      lectureSectionsCache.set(tree, sections)
      lectureSectionsByDoc.set(target.state.doc, sections)
      lectureLayoutCache = undefined
      lectureNeedsRebuild = false
    })
    target.dispatch({effects: refreshPreviewDecorations.of(null)})
  }, 140)
}

function firstVisibleLectureDecoration(ends, offset) {
  let low = 0, high = ends.length
  while (low < high) {
    const middle = (low + high) >>> 1
    if (ends[middle] < offset) low = middle + 1
    else high = middle
  }
  return low
}

const headingSubtreeCache = new WeakMap()
const listSubtreeCache = new WeakMap()

function headingSubtreeSummary(node) {
  let summary = headingSubtreeCache.get(node)
  if (summary) return summary
  const level = headingLevel(node.type.name)
  if (level) {
    summary = {level, counts: null}
    headingSubtreeCache.set(node, summary)
    return summary
  }
  const name = node.type.name
  if (name && !["Document", "Blockquote", "BulletList", "OrderedList", "ListItem"].includes(name)) {
    summary = {level: 0, counts: null}
    headingSubtreeCache.set(node, summary)
    return summary
  }
  let counts = null
  const {children} = node
  for (let i = 0; i < children.length; i++) {
    const child = children[i]
    if (!(child instanceof Tree)) continue
    const sub = headingSubtreeSummary(child)
    if (sub.level) {
      if (!counts) counts = [0, 0, 0, 0, 0, 0]
      counts[sub.level - 1]++
      counts.fill(0, sub.level)
    } else if (sub.counts) {
      if (!counts) {
        counts = sub.counts.slice()
      } else {
        let firstNonZero = -1
        for (let k = 0; k < 6; k++) if (sub.counts[k]) { firstNonZero = k; break }
        if (firstNonZero >= 0) {
          counts[firstNonZero] += sub.counts[firstNonZero]
          for (let k = firstNonZero + 1; k < 6; k++) counts[k] = sub.counts[k]
        }
      }
    }
  }
  summary = {level: 0, counts}
  headingSubtreeCache.set(node, summary)
  return summary
}

function headingPrefixOrdinal(state, start) {
  const tree = syntaxTree(state)
  const counts = [0, 0, 0, 0, 0, 0]
  let found = 1
  const visit = (node, offset) => {
    const level = headingLevel(node.type.name)
    if (level) {
      counts[level - 1]++
      counts.fill(0, level)
      if (offset === start) { found = counts[level - 1]; return true }
      return false
    }
    const name = node.type.name
    if (name && !["Document", "Blockquote", "BulletList", "OrderedList", "ListItem"].includes(name)) return false
    const {children, positions} = node
    for (let i = 0; i < children.length; i++) {
      const child = children[i]
      if (!(child instanceof Tree)) continue
      const childStart = offset + positions[i]
      const childEnd = childStart + child.length
      if (childEnd <= start) {
        const sub = headingSubtreeSummary(child)
        if (sub.level) {
          counts[sub.level - 1]++
          counts.fill(0, sub.level)
        } else if (sub.counts) {
          let firstNonZero = -1
          for (let k = 0; k < 6; k++) if (sub.counts[k]) { firstNonZero = k; break }
          if (firstNonZero >= 0) {
            counts[firstNonZero] += sub.counts[firstNonZero]
            for (let k = firstNonZero + 1; k < 6; k++) counts[k] = sub.counts[k]
          }
        }
      } else if (childStart <= start) {
        if (visit(child, childStart)) return true
      } else {
        break
      }
    }
    return false
  }
  visit(tree, 0)
  return found
}

function listItemSubtreeCount(node) {
  const cached = listSubtreeCache.get(node)
  if (cached !== undefined) return cached
  if (node.type.name === "ListItem") {
    const isTask = node.children.some(child => child instanceof Tree && child.type.name === "Task")
    const count = isTask ? 0 : 1
    listSubtreeCache.set(node, count)
    return count
  }
  if (!node.type.isAnonymous) {
    listSubtreeCache.set(node, 0)
    return 0
  }
  let total = 0
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i]
    if (child instanceof Tree) total += listItemSubtreeCount(child)
  }
  listSubtreeCache.set(node, total)
  return total
}

function listPrefixOrdinal(state, list, item) {
  const root = list.tree
  if (!root) return 1
  const target = item.from
  let ordinal = 0
  const visit = (node, offset) => {
    const {children, positions} = node
    for (let i = 0; i < children.length; i++) {
      const child = children[i]
      if (!(child instanceof Tree)) continue
      const childStart = offset + positions[i]
      const childEnd = childStart + child.length
      if (child.type.name === "ListItem") {
        const count = listItemSubtreeCount(child)
        if (childStart === target) {
          ordinal += count
          return true
        }
        if (childStart < target) ordinal += count
        else return true
      } else if (child.type.isAnonymous) {
        if (childEnd <= target) {
          ordinal += listItemSubtreeCount(child)
        } else if (childStart <= target) {
          if (visit(child, childStart)) return true
        } else {
          return true
        }
      }
    }
    return false
  }
  visit(root, list.from)
  return ordinal || 1
}

function refreshClassroomFocus(_event, view) {
  if (!classroomHierarchy) return
  queueMicrotask(() => {
    if (view.dom.isConnected) view.dispatch({effects: refreshPreviewDecorations.of(null)})
  })
}

let lastPreviewInfo = {ensured: true, treeLen: 0, viewportTo: 0, ms: 0, keptStale: false}
let lastHierarchyDiagTime = 0

function countFoldedRanges(state) {
  let count = 0
  foldedRanges(state).between(0, state.doc.length, () => { count++ })
  return count
}

function countFoldGutterSpans(view) {
  return view.dom.querySelectorAll(".cm-foldGutter .cm-gutterElement > span").length
}

const preview = ViewPlugin.fromClass(class {
  constructor(view) {
    this.editingCursors = []
    this.previousLayoutCache = new Map()
    this.decorations = this.compute(view)
  }
  update(update) {
    if (classroomHierarchy && !update.state.selection.main.empty &&
        update.transactions.some(transaction => transaction.isUserEvent("select"))) {
      update.view.dom.classList.remove("md-ime-composing")
    }
    const refreshed = update.transactions.some(transaction => transaction.effects.some(effect => effect.is(refreshPreviewDecorations)))
    if (refreshed) {
      this.previousLayoutCache.clear()
    } else if (update.docChanged) {
      let minChanged = Infinity
      update.changes.iterChangedRanges(fromA => { if (fromA < minChanged) minChanged = fromA })
      if (minChanged < Infinity && this.previousLayoutCache.size) {
        const lineFrom = update.startState.doc.lineAt(Math.min(minChanged, update.startState.doc.length)).from
        const cutoff = lineFrom > 0 ? update.startState.doc.lineAt(lineFrom - 1).from : 0
        for (const key of this.previousLayoutCache.keys()) {
          if (Number(key.slice(2)) >= cutoff) this.previousLayoutCache.delete(key)
        }
      }
    }
    if (update.docChanged) {
      const mosaicLeaf = Boolean(update.state.facet(mosaicSource))
      if (!mosaicLeaf) {
        const structural = shiftLectureCaches(update)
        if (structural || lectureNeedsRebuild) scheduleLectureRebuild(update.view, update.state)
      }
      this.editingCursors = this.editingCursors.map(position => update.changes.mapPos(position))
      this.decorations = this.decorations.map(update.changes)
      this.tableCells = this.tableCells.map(update.changes)
      this.hierarchyAtoms = this.hierarchyAtoms.map(update.changes)
    }
    const sourceHidden = update.view.dom.classList.contains("md-structure-source-hidden")
    if (!sourceHidden && (update.docChanged || update.selectionSet || update.viewportChanged || update.focusChanged ||
        update.startState.readOnly !== update.state.readOnly ||
        syntaxTree(update.startState) !== syntaxTree(update.state) ||
        refreshed ||
        update.view.composing !== this.composing)) {
      this.decorations = this.compute(update.view)
    }
  }
  compute(view) {
    return perf.measure("preview", () => this.computeInner(view))
  }
  computeInner(view) {
    const computeStarted = performance.now()
    this.composing = view.composing
    const {state} = view
    const ensured = perf.measure("parse", () => ensureSyntaxTree(state, view.viewport.to, 35))
    const tree = ensured ?? syntaxTree(state)
    const keptStale = Boolean(!ensured && tree.length < view.viewport.to && this.decorations?.size)
    lastPreviewInfo = {
      ensured: Boolean(ensured),
      treeLen: tree.length,
      viewportTo: view.viewport.to,
      ms: Math.round((performance.now() - computeStarted) * 100) / 100,
      keptStale
    }
    // Preserve mapped decorations when an incremental parse temporarily times out before the viewport.
    if (keptStale) {
      return this.decorations
    }
    const mosaic = state.facet(mosaicSource)
    const listDepthOffset = mosaic?.level >= 7 && mosaic.level <= 11 ? mosaic.level - 7 : 0
    const regionIndent = level => mosaic
      ? "max(0px,calc(var(--layout-" + level + "-indent,0px) - var(--mosaic-card-indent,0px)))"
      : "var(--layout-" + level + "-indent,0px)"
    const bodyLevel = (depth, from) => {
      const prefix = from != null ? classroomListPrefix(state.doc.lineAt(from).text) : null
      return 6 + (classroomHierarchy
        ? (prefix?.depth ?? Math.min(5, depth + listDepthOffset))
        : Math.max(Math.min(5, depth + listDepthOffset), prefix?.depth ?? 0))
    }
    // WebKit can keep keyboard focus in its editable DOM without document-level focus.
    const hasEditingFocus = !state.readOnly &&
      (view.hasFocus || classroomHierarchy && view.root.activeElement === view.contentDOM)
    const {main, ranges} = state.selection
    if (!hasEditingFocus) {
      this.editingCursors = []
    } else if (classroomHierarchy) {
      // A retained IME styling class must not keep source visible on a previous row.
      this.editingCursors = ranges.filter(range => range.to <= state.doc.lineAt(range.from).to)
        .map(range => range.head)
    } else if (ranges.every(range => range.empty)) {
      // Preserve source markers while extending an ordinary Markdown selection.
      this.editingCursors = ranges.map(range => range.head)
    }
    this.activeLine = classroomHierarchy && hasEditingFocus &&
      (main.empty || view.composing || view.dom.classList.contains("md-ime-composing"))
      ? state.doc.lineAt(main.head).from : null
    const tableHeaders = state.field(protectedTableHeaderOffsets, false)
    const activeLines = this.editingCursors.map(position => state.doc.lineAt(position))
      .filter(line => !tableHeaders?.includes(line.from))
    const editing = (from, to) => activeLines.some(line =>
      from <= line.to && (classroomHierarchy && from < to ? to > line.from : to >= line.from))
    const result = []
    const seen = new Set()
    const tableAlignments = new Map()
    const tableCells = []
    const hierarchyAtoms = []
    const concealHierarchy = (from, to, widget) => {
      if (from >= to) return
      const replacement = widget ? Decoration.replace({widget}).range(from, to) : hidden.range(from, to)
      result.push(replacement)
      hierarchyAtoms.push(replacement)
    }
    const clampPrefixConcealEnd = (line, end) => {
      if (!line.text.includes("<!--")) return end
      const kp = parseKPTag(line.text)
      return kp ? Math.min(end, line.from + kp.from) : end
    }
    const decorateRow = (row, from, to) => {
      const table = row.parent
      if (!table) return
      if (!tableAlignments.has(table.from)) {
        const rule = table.getChild("TableDelimiter")
        const separators = rule && state.sliceDoc(rule.from, rule.to).trim().replace(/^\||\|$/g, "").split("|")
        tableAlignments.set(table.from, (separators || []).map(raw => {
          const column = raw.trim()
          return column.endsWith(":") ? column.startsWith(":") ? "center" : "right" : "left"
        }))
      }
      const alignment = tableAlignments.get(table.from)
      const text = state.sliceDoc(from, to)
      const pipes = row.getChildren("TableDelimiter").map(pipe => pipe.from)
      if (!text.startsWith("|")) pipes.unshift(from - 1)
      if (!text.endsWith("|")) pipes.push(to)
      const columns = alignment.length || Math.max(1, pipes.length - 1)
      const cells = row.getChildren("TableCell")
      let cellIndex = 0
      let cursor = from
      const hideGap = end => {
        if (end > cursor) result.push(hidden.range(cursor, end))
        cursor = end
      }
      result.push(Decoration.line({class: "md-table-preview", attributes: {
        style: "--table-columns:" + columns
      }}).range(state.doc.lineAt(from).from))
      for (let column = 0; column < columns; column++) {
        const start = pipes[column] === undefined ? to : pipes[column] + 1
        const end = pipes[column + 1] ?? to
        const cell = cells[cellIndex]
        if (cell && cell.from >= start && cell.to <= end) {
          hideGap(cell.from)
          const className = "md-table-cell md-align-" + (alignment[column] || "left")
          tableCells.push(Decoration.mark({class: className}).range(cell.from, cell.to))
          cellIndex++
          cursor = cell.to
        } else {
          hideGap(end)
          result.push(emptyCell.range(end))
        }
      }
      hideGap(to)
    }
    const lineClass = (from, name, style) => {
      const line = state.doc.lineAt(from)
      const id = line.from + name
      if (!seen.has(id)) {
        seen.add(id)
        result.push(Decoration.line({class: name, attributes: style ? {style} : undefined}).range(line.from))
      }
    }
    const laidOut = new Set()
    const layoutBlock = (from, to, level, visible, extraIndent = "") => {
      const first = state.doc.lineAt(from).number
      const last = state.doc.lineAt(Math.max(from, to - 1)).number
      const start = Math.max(first, state.doc.lineAt(visible.from).number)
      const end = Math.min(last, state.doc.lineAt(visible.to).number)
      for (let number = start; number <= end; number++) {
        const {from: position, to: lineEnd, text} = state.doc.line(number)
        if (laidOut.has(position)) continue
        laidOut.add(position)
        const listPrefix = level >= 7 && level <= 11 ? classroomListPrefix(text) : null
        const rowLevel = listPrefix
          ? (classroomHierarchy ? 6 + listPrefix.depth : Math.max(level, 6 + listPrefix.depth))
          : level
        const key = "--layout-" + rowLevel + "-"
        const inset = "var(" + key + "indent,0px)"
        const style = "--md-configured-indent:" + (extraIndent ? "calc(" + inset + " + " + extraIndent + ")" : inset) +
          ";--md-height:var(" + key + "height,1.62)" +
          (classroomHierarchy ? ";--lecture-row-number:var(--lecture-num-" + rowLevel + ");--md-row-align:var(" + key + "align,start)" : "") +
          ";--md-band:var(" + key + "band,none);--md-weight:var(" + key + "weight," + (level <= 6 ? "650" : "400") + ")" +
          ";--md-decoration:var(" + key + "decoration,none);--md-level-highlight:var(" + key + "highlight,transparent)" +
          (number === first ? ";--md-before:var(" + key + "before,0px)" : "") +
          (number === last ? ";--md-after:var(" + key + "after,0px)" : "")
        const bodyLevel = rowLevel - 6
        const className = rowLevel === 13 ? "md-level-layout md-plain-body"
          : bodyLevel >= 2 && bodyLevel <= 5 ? "md-level-layout md-body-" + bodyLevel : "md-level-layout"
        result.push(Decoration.line({class: className, attributes: {style}}).range(position))
        if (highlightedLevels.has(rowLevel)) {
          const prefix = /^[ \t]*(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)/.exec(text)?.[0].length ?? 0
          const textStart = Math.max(position + prefix, from)
          if (textStart < lineEnd) result.push(Decoration.mark({class: "md-level-inline"}).range(textStart, lineEnd))
        }
      }
    }
    const classroomMarkerWidth = label => {
      const units = Array.from(label).reduce((sum, char) => sum + (/[\u2e80-\uffff]/u.test(char) ? 1 : .60), 0)
      return "calc(" + units + " * var(--lecture-number-size,1em))"
    }
    const paintedListMarkers = new Set()
    const drawClassroomListMarker = (line, end, label, ordered, imageOnly = false) => {
      if (paintedListMarkers.has(line.from)) return
      paintedListMarkers.add(line.from)
      const width = classroomMarkerWidth(label)
      const attributes = {
        "data-classroom-marker": label,
        style: "--list-hang:" + width + ";--list-marker-width:" + width + ";--list-indent:0ch"
      }
      lineClass(line.from, "md-list")
      result.push(Decoration.line({
        class: "md-list-hanging md-classroom-list-marker" + (ordered ? " md-classroom-list-number" : ""),
        attributes
      }).range(line.from))
      if (label && !imageOnly) {
        const widget = new LevelPrefixWidget(label, "md-classroom-list-label")
        result.push(Decoration.widget({widget, side: -20}).range(line.from))
      }
      concealHierarchy(line.from, clampPrefixConcealEnd(line, end))
    }
    const headingLabel = (level, from) => {
      const template = levelPrefixes[level - 1]
      if (!template) return ""
      const ordinal = levelPrefixUsesOrdinal(template)
        ? headingPrefixOrdinal(mosaic ? editor.state : state, mosaic ? mosaic.from() + from : from) : 1
      return levelPrefixLabel(template, ordinal)
    }
    const prefixWidth = (label, lineStyle) => {
      if (!label) return 0
      const key = lineStyle + "\0" + label
      if (!prefixWidths.has(key)) {
        const sample = document.createElement("div")
        sample.className = "cm-line " + lineStyle
        sample.style.cssText = "position:absolute;visibility:hidden;white-space:pre;pointer-events:none"
        const level = Number(lineStyle.match(/md-h([1-6])$/)?.[1] ?? 12)
        sample.style.fontWeight = "var(--layout-" + level + "-weight," + (level === 12 ? 400 : 650) + ")"
        const widget = (classroomHierarchy && lineStyle.startsWith("md-heading")
          ? new ClassroomHeadingPrefixWidget(label) : new LevelPrefixWidget(label, "md-level-prefix md-heading-prefix")).toDOM()
        sample.append(widget)
        view.scrollDOM.append(sample)
        const width = widget.getBoundingClientRect().width + parseFloat(getComputedStyle(widget).marginInlineEnd)
        sample.remove()
        prefixWidths.set(key, width)
      }
      return prefixWidths.get(key)
    }
    const hangPrefix = (position, label, level) => {
      const align = document.documentElement.style.getPropertyValue("--layout-" + level + "-align")
      if (align === "center" || align === "right") return
      const width = prefixWidth(label, level === 12 ? "md-quote" : "md-heading md-h" + level)
      result.push(Decoration.line({class: "md-prefix-hanging", attributes: {
        style: "--md-prefix-width:" + width + "px"
      }}).range(position))
    }
    const previousLineLayout = (from, alignContent = false) => {
      const cache = this.previousLayoutCache
      const cachePrefix = alignContent ? "a:" : "p:"
      const startLine = state.doc.lineAt(from)
      const startKey = cachePrefix + startLine.from
      const cached = cache.get(startKey)
      if (cached) return cached
      const visited = [startKey]
      const finish = value => {
        for (const key of visited) cache.set(key, value)
        return value
      }
      let number = startLine.number - 1
      while (number >= 1) {
        const line = state.doc.line(number)
        const key = cachePrefix + line.from
        if (line.text.trim().length > 0
            && (!classroomHierarchy || line.text.trim() !== classroomPlainMarker)
            && !/^<!--[\t ]*ateaching-h3\b[^\r\n]*-->$/.test(line.text.trim())) {
          const start = classroomHierarchy ? line.from + line.text.search(/\S/) : line.from
          const cursor = tree.resolveInner(start, 1)
          if (classroomHierarchy && alignContent) {
            let alignedBlock = null
            for (let cur = cursor; cur; cur = cur.parent) {
              if (cur.name === "Table" || cur.name === "Paragraph" && isImageOnlyParagraph(cur) ||
                  cur.name === "HTMLBlock" && /^<img\b/i.test(state.sliceDoc(cur.from, cur.to).trim())) {
                alignedBlock = cur
                break
              }
            }
            if (alignedBlock) {
              const blockLine = state.doc.lineAt(alignedBlock.from)
              const blockKey = cachePrefix + blockLine.from
              const hit = cache.get(blockKey)
              if (hit) return finish(hit)
              visited.push(blockKey)
              number = blockLine.number - 1
              continue
            }
          }
          let depth = 0
          let quoted = false
          for (let cur = cursor; cur; cur = cur.parent) {
            const h = headingLevel(cur.name)
            if (h) {
              const width = classroomHierarchy && alignContent
                ? prefixWidth(headingLabel(h, cur.from), "md-heading md-h" + h) : 0
              return finish([h, width ? width + "px" : ""])
            }
            if (cur.name === "Blockquote") quoted = true
            if (cur.name === "ListItem") depth++
          }
          if (quoted) {
            const width = classroomHierarchy && alignContent
              ? 15 + prefixWidth(levelPrefixLabel(levelPrefixes[11], 1), "md-quote") : 0
            return finish([12, width ? width + "px" : ""])
          }
          if (depth > 0) {
            const level = bodyLevel(depth, start)
            let item = cursor
            while (item && item.name !== "ListItem") item = item.parent
            const itemLine = item ? state.doc.lineAt(item.from) : line
            const marker = /^([ \t]*)(?:[-+*]|\d{1,9}[.)])[ \t]+/.exec(itemLine.text)
            if (classroomHierarchy && alignContent && marker) {
              const list = item?.parent
              const head = item?.getChild("ListMark")
              const template = levelPrefixes[level - 1]
              const ordinal = template && levelPrefixUsesOrdinal(template) && list && item
                ? listPrefixOrdinal(state, list, item) : 1
              const label = template ? levelPrefixLabel(template, ordinal) : head ? listMarker(state, head) : "•"
              const width = label && !item?.getChild("Task")
                ? "calc(" + classroomMarkerWidth(label) + " + var(--lecture-number-spacing,.45em))" : ""
              return finish([level, width])
            }
            return finish([level])
          }
          return finish([classroomHierarchy || singleListTableActive ? 7 : 13])
        }
        const hit = cache.get(key)
        if (hit) return finish(hit)
        visited.push(key)
        number--
      }
      return finish([classroomHierarchy || singleListTableActive ? 7 : 13])
    }
    const previousLineIndentLevel = from => previousLineLayout(from)[0]
    const layoutAfterPreviousContent = (from, to, visible) => {
      const [level, extra] = previousLineLayout(from, true)
      layoutBlock(from, to, level, visible, extra)
    }
    const isImageOnlyText = text => {
      const raw = text.trim()
      if (!raw) return false
      return /^(?:!\[[^\]]*\]\([^)]+\)(?:\{\s*width\s*=\s*\d+\s*\})?|<img\b[^<>]*>)$/i.test(raw)
    }
    const isImageOnlyParagraph = paragraph => {
      const prefix = state.sliceDoc(paragraph.from, Math.min(paragraph.to, paragraph.from + 32)).trimStart()
      if (prefix && prefix[0] !== "!" && prefix[0] !== "<") return false
      return isImageOnlyText(state.sliceDoc(paragraph.from, paragraph.to))
    }
    for (const visible of view.visibleRanges) tree.iterate({
      from: visible.from, to: visible.to,
      enter: node => {
        const {from, to, name} = node
        const level = headingLevel(name)
        if (level) {
          lineClass(from, "md-heading md-h" + level)
          if (isImageOnlyText(state.sliceDoc(from, to).replace(/^#{1,6}[ \t]+/, ""))) {
            lineClass(from, "md-image-only")
          }
          layoutBlock(from, state.doc.lineAt(from).to, level, visible)
          if (from >= visible.from && from <= visible.to && (classroomHierarchy || !editing(from, to))) {
            const label = headingLabel(level, from)
            if (label) {
              if (classroomHierarchy) hangPrefix(from, label, level)
              result.push(Decoration.widget({
                widget: classroomHierarchy ? new ClassroomHeadingPrefixWidget(label)
                  : new LevelPrefixWidget(label, "md-level-prefix md-heading-prefix"),
                side: -1
              }).range(from))
            }
          }
          if (name.startsWith("Setext") && state.doc.lineAt(from).number !== state.doc.lineAt(to).number)
            lineClass(to, editing(from, to) ? "md-source-marker" : "md-setext-marker")
        }
        if (name === "Paragraph" || name === "Task") {
          const imageOnly = name === "Paragraph" && isImageOnlyParagraph(node.node)
          let depth = 0
          let quoted = false
          for (let parent = node.node.parent; parent; parent = parent.parent) {
            if (parent.name === "ListItem") depth++
            if (parent.name === "Blockquote") quoted = true
          }
          if (!quoted) {
            if (classroomHierarchy && imageOnly && !classroomListPrefix(state.doc.lineAt(from).text)) {
              layoutAfterPreviousContent(from, to, visible)
            }
            const fallbackBodyLevel = classroomHierarchy || singleListTableActive ? 7 : 13
            const level = depth > 0
              ? bodyLevel(depth, from)
              : (imageOnly ? previousLineIndentLevel(from) : fallbackBodyLevel)
            layoutBlock(from, to, level, visible)
            if (classroomHierarchy && name === "Paragraph" && depth > 0 && !imageOnly) {
              const first = state.doc.lineAt(Math.max(from, visible.from)).number
              const last = state.doc.lineAt(Math.min(to, visible.to)).number
              for (let number = first; number <= last; number++) {
                const line = state.doc.line(number)
                const prefix = classroomListPrefix(line.text)
                if (!prefix || line.from + prefix.from < from || line.from + prefix.to > to) continue
                // CommonMark may treat a two-space-shifted numbered item as continuation text.
                const ordered = /^\d/.test(prefix.mark)
                const template = levelPrefixes[5 + prefix.depth]
                const label = template
                  ? levelPrefixLabel(template, ordered ? parseInt(prefix.mark, 10) : 1)
                  : ordered ? prefix.mark : "•"
                drawClassroomListMarker(line, line.from + prefix.to, label, ordered)
              }
            }
          }
          if (imageOnly) lineClass(from, "md-image-only")
        }
        if (name === "Table" || name === "HTMLBlock" && /^<img\b/i.test(state.sliceDoc(from, to).trim())) {
          layoutAfterPreviousContent(from, to, visible)
          if (name === "HTMLBlock" && isImageOnlyParagraph(node.node)) lineClass(from, "md-image-only")
        }
        if (name === "HTMLBlock" || name === "CommentBlock") {
          const trimmedBlock = state.sliceDoc(from, to).trim()
          if ((classroomHierarchy && trimmedBlock === classroomPlainMarker)
              || /^<!--[\t ]*ateaching-h3\b[^\r\n]*-->$/.test(trimmedBlock)) {
            lineClass(from, "md-classroom-plain-marker")
            concealHierarchy(from, to)
            return false
          }
        }
        if (name === "Blockquote") layoutBlock(from, to, 12, visible)
        if (name === "Blockquote" || name === "CodeBlock" || name === "FencedCode") {
          const isRenderedMermaid = name === "FencedCode" && !editing(from, to) && to - from <= 8192 && diagramURL && (() => {
            const info = node.node.getChild("CodeInfo")
            const text = node.node.getChild("CodeText")
            const fences = node.node.getChildren("CodeMark")
            return Boolean(info && text && fences.length === 2 && state.sliceDoc(info.from, info.to).trim() === "mermaid")
          })()
          if (classroomHierarchy && name === "FencedCode" &&
              state.sliceDoc(node.node.getChild("CodeInfo")?.from ?? from, node.node.getChild("CodeInfo")?.to ?? from).trim() === "mermaid") {
            layoutAfterPreviousContent(from, to, visible)
          } else if (name === "CodeBlock" || name === "FencedCode") {
            layoutBlock(from, to, previousLineIndentLevel(from), visible)
          }
          const first = state.doc.lineAt(Math.max(from, visible.from))
          const end = Math.min(to - 1, visible.to)
          const startNumber = state.doc.lineAt(from).number
          const endNumber = state.doc.lineAt(to - 1).number
          for (let number = first.number; number <= state.doc.lines; number++) {
            const line = state.doc.line(number)
            if (line.from > end) break
            if (name === "Blockquote") {
              lineClass(line.from, "md-quote")
            } else if (!isRenderedMermaid) {
              lineClass(line.from, "md-code-block")
              if (number === startNumber) lineClass(line.from, "md-box-start")
              if (number === endNumber) lineClass(line.from, "md-box-end")
            }
          }
        }
        if (classroomHierarchy && name === "HeaderMark" &&
            node.node.parent?.name.startsWith("ATXHeading") && from === node.node.parent.from) {
          const line = state.doc.lineAt(from)
          let end = to
          while (end < line.to && /[ \t]/.test(state.sliceDoc(end, end + 1))) end++
          concealHierarchy(line.from, clampPrefixConcealEnd(line, end))
          return false
        }
        if (name === "ListMark" && from >= visible.from && to <= visible.to) {
          lineClass(from, "md-list")
          const line = state.doc.lineAt(from)
          let end = to
          while (end < line.to && /[ \t]/.test(state.sliceDoc(end, end + 1))) end++
          end = clampPrefixConcealEnd(line, end)
          const active = editing(from, to)
          const item = node.node.parent
          const task = item?.getChild("Task")
          if (end === line.to && !task && !item?.getChild("Paragraph")) {
            let depth = 0
            let quoted = false
            for (let parent = item; parent; parent = parent.parent) {
              if (parent.name === "ListItem") depth++
              if (parent.name === "Blockquote") quoted = true
            }
            if (!quoted) layoutBlock(from, to, depth > 0 ? bodyLevel(depth, from) : (classroomHierarchy || singleListTableActive ? 7 : 13), visible)
          }
          if (task) {
            if (classroomHierarchy) concealHierarchy(from, end)
            else if (!active) result.push(hidden.range(from, end))
          } else {
            const list = item?.parent
            const ordered = list?.name === "OrderedList"
            let template = ""
            if ((!active || classroomHierarchy) && levelPrefixes.length) {
              let listDepth = 0
              for (let parent = list; parent; parent = parent.parent) {
                if (parent.name === "BulletList" || parent.name === "OrderedList") listDepth++
              }
              template = levelPrefixes[bodyLevel(Math.max(1, listDepth), from) - 1]
            }
            const ordinal = template && levelPrefixUsesOrdinal(template) && list ? listPrefixOrdinal(state, list, item) : 1
            const label = template ? levelPrefixLabel(template, ordinal) : listMarker(state, node.node)
            const markerClass = ordered ? "md-list-marker md-list-number" : "md-list-marker md-list-bullet"
            const prefix = state.sliceDoc(line.from, from)
            const standaloneMarker = /^[ \t]*$/.test(prefix)
            if (classroomHierarchy && standaloneMarker) {
              // Reserve the same marker space as text without painting a label on image rows.
              const imageOnly = isImageOnlyText(line.text.slice(end - line.from))
              if (imageOnly) layoutBlock(line.from, line.to, bodyLevel(1, from), visible)
              drawClassroomListMarker(line, end, label, ordered, imageOnly)
              return false
            }
            if (standaloneMarker) {
              let indent = 0
              for (const char of prefix) indent += char === "\t" ? 4 - indent % 4 : 1
              const width = label ? Math.max(3, ordered || template ? label.length + 1 : 3) * 0.65 : 0
              const attributes = {
                style: "--list-hang:calc(" + indent + "ch + " + width + "em);--list-marker-width:" + width + "em;--list-indent:" + indent + "ch"
              }
              result.push(Decoration.line({class: "md-list-hanging", attributes}).range(line.from))
              if (indent) result.push(Decoration.mark({class: "md-list-indent"}).range(line.from, from))
              if (active) {
                result.push(Decoration.mark({class: "md-list-marker md-list-source",
                  attributes: {"data-list-space": state.sliceDoc(to, end)}
                }).range(from, end))
                if (end > to) result.push(Decoration.mark({class: "md-list-source-space"}).range(to, end))
                result.push(Decoration.mark({class: ordered ? "md-list-source-symbol md-list-number" : "md-list-source-symbol md-list-bullet"}).range(from, to))
              }
            }
            if (classroomHierarchy) {
              concealHierarchy(from, end, new LevelPrefixWidget(label, markerClass + " md-level-prefix"))
            } else if (!active) {
              const widget = template
                ? new LevelPrefixWidget(label, markerClass + " md-level-prefix")
                : new TextWidget(label, markerClass)
              result.push(Decoration.replace({widget}).range(from, end))
            }
          }
        }
        if (name === "TableHeader" || name === "TableRow") {
          lineClass(from, name === "TableHeader" ? "md-table-header" : "md-table-row")
          if (name === "TableHeader") lineClass(from, "md-box-start")
          if (!node.node.nextSibling) lineClass(from, "md-box-end")
          if (!editing(from, to)) decorateRow(node.node, from, to)
        }
        if (name === "TableDelimiter" && node.node.parent?.name === "Table" && !editing(from, to)) {
          lineClass(from, "md-table-rule")
          if (!node.node.nextSibling) lineClass(from, "md-box-end")
          result.push(hidden.range(from, to))
        }
        if (!editing(from, to) && from >= visible.from && to <= visible.to) {
          if (name === "TeachingHTML") {
            result.push(Decoration.replace({widget: new HTMLWidget(state.sliceDoc(from, to))}).range(from, to))
            return false
          }
          if (name === "TeachingBreak") {
            result.push(Decoration.replace({widget: new BreakWidget()}).range(from, to))
            return false
          }
          if (name === "Entity" || name === "Escape") {
            const source = state.sliceDoc(from, to)
            const text = name === "Entity" ? decodedEntity(source) : source.slice(1)
            if (source !== text) {
              const widget = new TextWidget(text, "md-text-token")
              result.push(Decoration.replace({widget}).range(from, to))
            }
          }
          if (name === "Image" || name === "TeachingImage" || name === "HTMLBlock") {
            const url = node.node.getChild("URL")
            const raw = state.sliceDoc(from, to)
            const attribute = name === "Image" ? null : /^<img\b[^<>]*?\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')[^<>]*>\s*$/i.exec(raw)
            const source = url ? state.sliceDoc(url.from, url.to).replace(/^<|>$/g, "") : attribute && (attribute[1] ?? attribute[2])
            if (source && !/^(?:[a-z][a-z0-9+.-]*:|[\/])/i.test(source) && !raw.includes("\n")) {
              const alt = name === "Image" ? state.sliceDoc(from + 2, node.node.getChildren("LinkMark")[1]?.from ?? to) : "课件图片"
              const tail = state.sliceDoc(to, state.doc.lineAt(to).to)
              const suffix = name === "Image" && /^\{\s*width\s*=\s*(\d+)\s*\}/i.exec(tail)
              const width = Math.min(2000, Number(suffix?.[1] ?? (attribute && /\bwidth\s*=\s*["']?(\d+)/i.exec(raw)?.[1])) || 0)
              const suffixLength = name === "Image" ? imageWidthSuffix.exec(tail)?.[0].length ?? 0 : 0
              result.push(Decoration.replace({widget: new ImageWidget(source, alt, width, to - from + suffixLength)}).range(from, to))
              if (suffix) result.push(hidden.range(to, to + suffix[0].length))
              return false
            }
          }
          if (name === "TeachingImage") {
            result.push(Decoration.replace({widget: new HTMLWidget(state.sliceDoc(from, to))}).range(from, to))
            return false
          }
          if (name === "TaskMarker") {
            result.push(Decoration.replace({widget: new TaskWidget(/x/i.test(state.sliceDoc(from, to)))}).range(from, to))
            return false
          }
        }
        if (name === "InlineFormula" && from >= visible.from && to <= visible.to) {
          if (!editing(from, to)) {
            const widget = new FormulaWidget(state.sliceDoc(from, to))
            result.push(Decoration.replace({widget}).range(from, to))
          }
          return false
        }
        if (name === "HTMLBlock" && !editing(from, to) && to - from <= 8192) {
          const source = state.sliceDoc(from, to)
          if (/^\s*</.test(source)) {
            const first = state.doc.lineAt(from), last = state.doc.lineAt(Math.max(from, to - 1))
            for (let number = Math.max(first.number, state.doc.lineAt(visible.from).number);
                 number <= Math.min(last.number, state.doc.lineAt(visible.to).number); number++) {
              const line = state.doc.line(number)
              const end = Math.min(line.to, to)
              if (number === first.number) {
                result.push(Decoration.replace({widget: new HTMLWidget(source)}).range(from, end))
              } else {
                lineClass(line.from, "md-formula-closed")
                if (line.from < end) result.push(hidden.range(line.from, end))
              }
            }
            return false
          }
        }
        if (name === "FencedCode" && !editing(from, to) && to - from <= 8192 && diagramURL) {
          const info = node.node.getChild("CodeInfo")
          const text = node.node.getChild("CodeText")
          const fences = node.node.getChildren("CodeMark")
          if (info && text && fences.length === 2 && state.sliceDoc(info.from, info.to).trim() === "mermaid") {
            const first = state.doc.lineAt(from), last = state.doc.lineAt(to)
            for (let number = Math.max(first.number, state.doc.lineAt(visible.from).number);
                 number <= Math.min(last.number, state.doc.lineAt(visible.to).number); number++) {
              const line = state.doc.line(number)
              if (number === first.number) {
                const widget = new DiagramWidget(state.sliceDoc(text.from, text.to))
                result.push(Decoration.replace({widget}).range(from, line.to))
              } else {
                lineClass(line.from, "md-formula-closed")
                if (line.length) result.push(hidden.range(line.from, line.to))
              }
            }
            return false
          }
        }
        if (name === "DisplayFormula") {
          const first = state.doc.lineAt(from), last = state.doc.lineAt(to)
          if (!editing(from, to) && to - from <= 8192 && mathAt(state.sliceDoc(from, to).trim())) {
            for (let n = Math.max(first.number, state.doc.lineAt(visible.from).number);
                 n <= Math.min(last.number, state.doc.lineAt(visible.to).number); n++) {
              const line = state.doc.line(n)
              if (n === first.number) {
                const widget = new FormulaWidget(state.sliceDoc(from, to))
                result.push(Decoration.replace({widget}).range(from, line.to))
              } else {
                lineClass(line.from, "md-formula-closed")
                if (line.length) result.push(hidden.range(line.from, line.to))
              }
            }
            return false
          }
          lineClass(from, "md-source-marker")
        }
        if (name === "HorizontalRule" && !editing(from, to)) {
          lineClass(from, "md-rule")
          result.push(hidden.range(from, to))
          return false
        }
        if (name === "LinkReference" && /^\[\^/.test(state.sliceDoc(from, from + 2))) {
          lineClass(from, "md-footnote-definition")
        }
        const imageURL = classroomHierarchy && name === "URL" && node.node.parent?.name === "Image"
        const style = imageURL ? "md-image-source" : spanStyles[name]
        if (style && from < to) result.push(Decoration.mark({class: style}).range(from, to))
        if (classroomHierarchy && name === "QuoteMark" && from >= visible.from && to <= visible.to) {
          const line = state.doc.lineAt(from)
          let end = to
          while (end < line.to && /[ \t]/.test(state.sliceDoc(end, end + 1))) end++
          end = clampPrefixConcealEnd(line, end)
          const first = /^[ \t]*$/.test(state.sliceDoc(line.from, from))
          const label = first ? levelPrefixLabel(levelPrefixes[11], 1) : ""
          if (label) hangPrefix(line.from, label, 12)
          concealHierarchy(first ? line.from : from, end,
            label ? new LevelPrefixWidget(label, "md-level-prefix md-heading-prefix") : undefined)
          return
        }
        if (from >= visible.from && to <= visible.to && from < to && !editing(from, to)) {
          const parent = node.node.parent?.name
          if (markers.has(name) ||
              (parent === "Link" && (name === "URL" || name === "LinkTitle" || name === "LinkLabel")) ||
              (name === "CodeInfo" && parent === "FencedCode")) {
            let end = name === "HardBreak" ? state.doc.lineAt(from).to : to
            if (name === "HeaderMark" || name === "QuoteMark")
              while (state.sliceDoc(end, end + 1) === " ") end++
            if (end > from) {
              const template = name === "QuoteMark" && node.node.parent?.from === from ? levelPrefixes[11] : ""
              const label = levelPrefixLabel(template, 1)
              if (label) {
                const widget = new LevelPrefixWidget(label, "md-level-prefix md-heading-prefix")
                result.push(Decoration.replace({widget}).range(from, end))
              } else {
                result.push(hidden.range(from, end))
              }
            }
          }
        }
      }
    })
    if (classroomHierarchy && lectureDecorationLevels.size) {
      // Card editors hold slices of the document, but areas may span several cards.
      const source = mosaic ? editor.state : state
      const offset = mosaic?.from() ?? 0
      const {sections: layoutSections, ends} = lectureLayoutSections(source)
      const paintedRows = new Set()
      for (const visible of view.visibleRanges) {
        const first = state.doc.lineAt(visible.from)
        let index = firstVisibleLectureDecoration(ends, offset + first.from)
        let regions = []
        const end = state.doc.lineAt(visible.to).number
        for (let row = first.number; row <= end; row++) {
          const line = state.doc.line(row)
          const from = offset + line.from, to = offset + line.to
          regions = regions.filter(region => region.to > from)
          let rule
          while (index < layoutSections.length && layoutSections[index].from <= to) {
            const section = layoutSections[index++]
            if (section.rule && section.from >= from) rule = section
            if (section.region && section.to > from) regions.push(section)
          }
          if (rule) {
            const level = rule.level
            lineClass(line.from, "md-lecture-rule", "--lecture-row-rule:var(--lecture-rule-" + level +
              ");--lecture-row-rule-accent:var(--lecture-accent-" + level + ",currentColor)" +
              ";--lecture-row-rule-edge:var(--lecture-rule-edge-" + level + ",bottom)" +
              ";--lecture-row-rule-before:var(--lecture-rule-before-" + level + ",0px)" +
              ";--lecture-row-rule-after:var(--lecture-rule-after-" + level + ",0px)")
          }
          const region = regions.at(-1)
          if (region) {
            let inner = "0px", right = "0px"
            const gaps = []
            const tintPadStarts = []
            const tintPadEnds = []
            const layers = regions.map(region => {
              const {level} = region
              const start = region.from >= from
              const end = region.to <= to + 1
              const tint = lectureDecorationLevels.get(level).region === "tint"
              const left = "max(" + inner + "," + regionIndent(level) + ")"
              const inset = "var(--lecture-inset-" + level + ",0px)"
              inner = "calc(" + left + " + " + (tint ? inset : "max(4px," + inset + ")") + ")"
              right = "calc(" + right + " + " + inset + ")"
              const layer = {level, start, end, left, right, tint}
              if (start) gaps.push("var(--lecture-spacing-" + level + ",0px)")
              if (tint && start) tintPadStarts.push("var(--lecture-tint-padding-" + level + ",0px)")
              if (tint && end) tintPadEnds.push("var(--lecture-tint-padding-" + level + ",0px)")
              return layer
            })
            lineClass(line.from, "md-lecture-question", "--lecture-row-inset:max(0px,calc(" + inner +
              " - var(--md-indent,0px)));--lecture-row-right-inset:" + right + ";--lecture-row-spacing:" + (gaps.length ? "max(" + gaps.join(",") + ")" : "0px") +
              ";--lecture-row-tint-pad-start:" + (tintPadStarts.length ? "calc(" + tintPadStarts.join(" + ") + ")" : "0px") +
              ";--lecture-row-tint-pad-end:" + (tintPadEnds.length ? "calc(" + tintPadEnds.join(" + ") + ")" : "0px"))
            if (gaps.length || tintPadStarts.length) lineClass(line.from, "md-lecture-question-start")
            if (tintPadEnds.length) lineClass(line.from, "md-lecture-question-end")
            if (!paintedRows.has(line.from)) {
              paintedRows.add(line.from)
              result.push(Decoration.widget({widget: new LectureRegionWidget(layers), side: -25}).range(line.from))
            }
          }
        }
      }
    }
    if (classroomHierarchy) {
      const decoratedKP = new Set()
      for (const visible of view.visibleRanges) {
        const start = state.doc.lineAt(visible.from).number
        const end = state.doc.lineAt(visible.to).number
        for (let number = start; number <= end; number++) {
          const line = state.doc.line(number)
          if (decoratedKP.has(line.from) || !line.text.includes("<!--")) continue
          decoratedKP.add(line.from)
          const kp = parseKPTag(line.text)
          if (!kp) continue
          concealHierarchy(line.from + kp.from, line.to)
          lineClass(line.from, "md-kp-row md-kp-row-l" + kp.level)
          if (kpShowInEditor) {
            const prefixLen = classroomMarker(state, line)?.length ?? 0
            const badgePos = Math.min(line.from + prefixLen, line.from + kp.from)
            const bodyEnd = Math.max(prefixLen, kp.from)
            const emptyBody = line.text.slice(Math.min(prefixLen, bodyEnd), bodyEnd).trim().length === 0
            const overlap = kp.from < prefixLen
            if (overlap || emptyBody) {
              const diagKey = `${line.number}|${prefixLen}|${kp.from}|${badgePos - line.from}|${line.text}`
              if (diagKey !== lastKPBadgeDiagKey) {
                lastKPBadgeDiagKey = diagKey
                sendProtectedDiag("kpBadgeState",
                  `row=${line.number} kp=L${kp.level} pfx=${prefixLen} kpFrom=${kp.from}` +
                  ` badgeCol=${badgePos - line.from} ovlp=${overlap ? 1 : 0} empty=${emptyBody ? 1 : 0}` +
                  ` text=${clipDiagText(line.text)}`)
              }
            }
            const label = kpLabels[kp.level] || (kp.level + "级")
            result.push(Decoration.widget({
              widget: new KnowledgePointBadgeWidget(kp.level, label, kp.uuid),
              side: -1
            }).range(badgePos))
          }
        }
      }
    }
    if (tableHeaders) {
      // Blank rows have no Markdown paragraph node until the first keystroke; lay them out
      // unconditionally so entering or leaving a blank row never shifts content below.
      for (const visible of view.visibleRanges) {
        const start = state.doc.lineAt(visible.from).number
        const end = state.doc.lineAt(visible.to).number
        for (let number = start; number <= end; number++) {
          const line = state.doc.line(number)
          if (!line.text.trim() && !laidOut.has(line.from)) layoutBlock(line.from, line.to, 7, visible)
        }
      }
    }
    if (classroomHierarchy && this.activeLine != null && !state.readOnly) {
      lineClass(this.activeLine, "md-classroom-active-line")
    }
    this.tableCells = Decoration.set(tableCells, true)
    this.hierarchyAtoms = Decoration.set(hierarchyAtoms, true)
    return Decoration.set(result, true)
  }
}, {
  eventObservers: {focus: refreshClassroomFocus, blur: refreshClassroomFocus},
  decorations: plugin => plugin.decorations,
  provide: plugin => [
    EditorView.outerDecorations.of(view => view.plugin(plugin)?.tableCells ?? Decoration.none),
    EditorView.atomicRanges.of(view => view.plugin(plugin)?.hierarchyAtoms ?? Decoration.none)
  ]
})

const headingsFold = foldService.of((state, from, to) => {
  const tree = syntaxTree(state)
  let node = tree.resolveInner(from, 1)
  while (node.parent && !headingLevel(node.name)) node = node.parent
  const level = headingLevel(node.name)
  if (!level || state.doc.lineAt(node.from).from !== from) return null
  let end = tree.length
  for (let sibling = node.nextSibling; sibling; sibling = sibling.nextSibling) {
    const nextLevel = headingLevel(sibling.name)
    if (nextLevel && nextLevel <= level) {
      end = Math.max(to, state.doc.lineAt(sibling.from).from - 1)
      break
    }
  }
  return end > to ? {from: to, to: end} : null
})

const followLink = EditorView.domEventHandlers({
  click(event, view) {
    if (event.button !== 0 || (!event.metaKey && !event.ctrlKey)) return false
    const pos = view.posAtCoords({x: event.clientX, y: event.clientY})
    if (pos == null) return false
    const tree = syntaxTree(view.state)
    let link = tree.resolveInner(pos, 1)
    while (link.parent && !["Link", "Autolink", "URL"].includes(link.name)) link = link.parent
    const target = link.name === "URL" ? link : link.getChild("URL")
    if (!target) return false
    const url = view.state.sliceDoc(target.from, target.to).replace(/^<|>$/g, "")
    if (!/^(?:https?:\/\/|mailto:|tel:)/i.test(url)) return false
    send({kind: "link", epoch, url})
    return true
  }
})

const host = window.webkit?.messageHandlers?.immersive
const send = payload => host?.postMessage(payload)
const remote = Transaction.remote
const lessonInkEditing = new Compartment()
const lessonInk = createLessonInk(() => send({kind: "lessonInkEscape", epoch}))
let classroomClipboardPaste
function lessonInkInputExtensions(blocked) {
  return [EditorState.readOnly.of(blocked), EditorView.editable.of(!blocked)]
}

let editor
let epoch = 0
let lastScrollLine
let lastScrollInset
let openingViewport
let revealGeneration = 0
let activeReveal = null
const revealMeasureKey = {}

function clearActiveReveal() {
  if (!activeReveal) return
  activeReveal.cleanup()
  activeReveal = null
}
let menuSelection
let hasLessonInsertionPosition = false
document.addEventListener("pointerdown", event => {
  if (classroomHierarchy && event.target.closest?.(".cm-content")) hasLessonInsertionPosition = true
}, true)
let insertionToken = 0

function captureInsertionTarget() {
  const {doc, selection} = editor.state
  const token = ++insertionToken
  menuSelection = {doc, selection, token}
  return {epoch, token, from: selection.main.from, to: selection.main.to}
}
let geometry
let inputRevision = 0
let scrollFrame
function scheduleScroll() {
  if (!scrollFrame) scrollFrame = requestAnimationFrame(() => {
    scrollFrame = undefined
    sendScroll()
  })
}
function sendScroll() {
  if (!editor || openingViewport || !editor.state.doc.length) return
  let position = structuredLecture.viewport()
  if (!position) {
    const scroller = editor.scrollDOM
    const top = editor.lineBlockAtHeight(Math.max(0, scroller.scrollTop - editor.documentPadding.top))
    const caret = editor.coordsAtPos(top.from, 1)
    position = {
      offset: top.from,
      inset: caret ? scroller.getBoundingClientRect().top - caret.top : 0
    }
  }
  const line = editor.state.doc.lineAt(position.offset).number - 1
  const inset = Math.round(position.inset)
  if (line === lastScrollLine && inset === lastScrollInset) return
  lastScrollLine = line
  lastScrollInset = inset
  send({kind: "scroll", epoch, line, inset})
}

// Capture only offsets and viewport geometry. Avoid layout reads during hit testing.
function installClickDiagnostics(view, sourceEpoch) {
  if (!host || view.state.doc.length < 100_000) return null
  let click
  let sequence = 0
  const snapshot = () => {
    const {anchor, head} = view.state.selection.main
    const {from, to} = view.viewport
    return [anchor, head, from, to, Math.round(view.scrollDOM.scrollTop)]
  }
  view.dom.addEventListener("pointerdown", event => {
    if (event.button !== 0 || !view.contentDOM.contains(event.target)) return
    const trace = {
      id: ++sequence, before: snapshot(), transactions: [],
      point: [Math.round(event.clientX), Math.round(event.clientY)],
      modifiers: Number(event.shiftKey) | Number(event.metaKey) * 2 | Number(event.altKey) * 4 | Number(event.ctrlKey) * 8
    }
    click = trace
    const owner = view.dom.ownerDocument
    const release = up => {
      if (up.pointerId === event.pointerId) {
        trace.up = snapshot()
        owner.removeEventListener("pointerup", release, true)
      }
    }
    owner.addEventListener("pointerup", release, true)
    setTimeout(() => {
      owner.removeEventListener("pointerup", release, true)
      if (editor !== view || epoch !== sourceEpoch) return
      send({kind: "clickTrace", epoch, ...trace, after: snapshot()})
      if (click === trace) click = undefined
    }, 300)
  }, true)
  return {
    transaction(update) {
      if (!click || click.transactions.length >= 8 || (!update.selectionSet && !update.viewportChanged)) return
      click.transactions.push({
        event: update.transactions[0]?.annotation(Transaction.userEvent) ?? "",
        scroll: update.transactions.some(tr => tr.scrollIntoView),
        state: snapshot()
      })
    },
    reveal(anchor) { if (click) click.reveal = anchor }
  }
}

// WebKit can scroll to the previous caret while CodeMirror takes focus.
const stableMouseSelection = EditorView.mouseSelectionStyle.of((view, event) => {
  if (event.button !== 0 || event.detail > 1 || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return null
  const origin = {x: event.clientX, y: event.clientY}
  const imageLength = imageSourceLengths.get(event.target)
  if (!imageLength && view.state.facet(mosaicSource)) return null
  let anchor = imageLength ? view.posAtDOM(event.target) + imageLength : view.posAtCoords(origin)
  if (anchor == null) return null
  const top = view.scrollDOM.scrollTop
  const left = view.scrollDOM.scrollLeft
  let dragging = false
  let first = true
  return {
    update(update) {
      if (update.docChanged) anchor = update.changes.mapPos(anchor)
      return false
    },
    get(current) {
      const distance = Math.hypot(current.clientX - origin.x, current.clientY - origin.y)
      dragging ||= distance >= 4
      if (first && !dragging) {
        if (Math.abs(view.scrollDOM.scrollTop - top) > 32) view.scrollDOM.scrollTop = top
        if (Math.abs(view.scrollDOM.scrollLeft - left) > 32) view.scrollDOM.scrollLeft = left
      }
      first = false
      if (!dragging) return EditorSelection.create([EditorSelection.cursor(anchor)])
      const head = view.posAtCoords({x: current.clientX, y: current.clientY}, false)
      return EditorSelection.create([EditorSelection.range(anchor, head)])
    }
  }
})

function editAt(offset, focus) {
  const effects = [EditorView.scrollIntoView(offset, {y: "start"})]
  foldedRanges(editor.state).between(offset, offset, (from, to) => effects.push(unfoldEffect.of({from, to})))
  editor.dispatch({selection: {anchor: offset}, effects})
  if (focus) editor.focus()
}
const structuredLecture = createStructuredLecture({
  edit: editAt, createEditor: createMosaicEditor,
  refreshPreview(view) { view.dispatch({effects: refreshPreviewDecorations.of(null)}) },
  highlight(view, from, to) { view.dispatch({effects: updateSearch.of([from, to])}) },
  moved: scheduleScroll
})

document.addEventListener("keydown", event => {
  if (markdownShortcuts.topicArrows === "off" || !event.shiftKey || event.isComposing ||
      event.metaKey || event.altKey || event.ctrlKey) return
  const direction = event.key === "ArrowUp" ? -1 : event.key === "ArrowDown" ? 1 : 0
  if (direction && structuredLecture.navigate(direction)) {
    event.preventDefault()
    event.stopPropagation()
  }
}, true)

function createMosaicEditor(parent, doc, bridge) {
  const onRoot = (command, typing = false) => view => {
    if (!view.composing) return structuredLecture.run(view, command, typing)
    return false
  }
  const view = new EditorView({
    parent, doc,
    dispatchTransactions: bridge.dispatch,
    extensions: [
      mosaicSource.of(bridge),
      Prec.highest(keymap.of([
        {key: "Enter", run: onRoot(view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
          const info = inspectProtectedLine(view.state, row)
          if (info) triggerProtectedEmptyAlert(view, row, info.kind)
        }), true),
         shift: onRoot(view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
          const info = inspectProtectedLine(view.state, row)
          if (info) triggerProtectedEmptyAlert(view, row, info.kind)
        }), true)},
        {key: "Mod-Enter", run: onRoot(view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
          const info = inspectProtectedLine(view.state, row)
          if (info) triggerProtectedEmptyAlert(view, row, info.kind)
        }), true)},
        {key: "ArrowLeft", run: onRoot(classroomLeft)},
        {key: "Backspace", run: onRoot(deleteClassroomLine)},
        {key: "Mod-z", run: onRoot(undo), shift: onRoot(redo)},
        {key: "Tab", run: onRoot(hierarchyTab(false, {
          classroom: true, isProtectedH3Line: (row, state) => isProtectedH3(state, row)
        })), shift: onRoot(hierarchyTab(true, {
          classroom: true, isProtectedH3Line: (row, state) => isProtectedH3(state, row)
        }))}
      ])),
      basicSetup,
      Prec.high(lineNumbers({
        formatNumber: localRow => String(editor.state.doc.lineAt(bridge.from()).number + localRow - 1)
      })),
      markdown({extensions: [GFM, formula, teachingInline, {remove: ["IndentedCode"]}]}),
      EditorView.lineWrapping, nativeSearch, preview, followLink, quickInput, stableMouseSelection, typingScroll, classroomCopy,
      EditorView.contentAttributes.of({"aria-label": "错落卡片编辑", spellcheck: "false"}),
      EditorView.domEventObservers({
        focus(_event, view) {
          const {main} = view.state.selection
          editor.dispatch({selection: {anchor: bridge.from() + main.anchor, head: bridge.from() + main.head}})
          bridge.focus()
        },
        compositionstart(_event, view) { view.dom.classList.add("md-ime-composing") },
        compositionend(_event, view) {
          view.dom.classList.remove("md-ime-composing")
          perf.measureExternal("compositionEnd", () => {
            finishQuickInputComposition(view)
            structuredLecture.run(view, root => { normalizeClassroomParagraphs(root, false, true); return true })
          })
        },
        blur(_event, view) {
          view.dom.classList.remove("md-ime-composing")
          perf.measureExternal("blurNormalize", () => {
            structuredLecture.run(view, root => { normalizeClassroomParagraphs(root, false, true); return true })
          })
        }
      }),
      EditorView.domEventHandlers({
        keydown(event, view) {
          if (handleKnowledgePointShortcut(event, view, true)) return true
          if (!event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || event.isComposing) return false
          const key = event.key.toLowerCase()
          if (key === markdownShortcuts.plain) {
            event.preventDefault()
            return true
          }
          if (key === markdownShortcuts.continue) {
            return structuredLecture.run(view, root => continueOrdinal(root, nextNumberedPrefix))
          }
          if (key === markdownShortcuts.comment) return structuredLecture.run(view, root => useComment(root, isProtectedH3))
          return false
        },
        contextmenu(event) {
          if (!host) return false
          window.immersive.requestMenu(event.clientX, event.clientY)
          return true
        }
      })
    ]
  })
  view.dom.addEventListener("paste", classroomClipboardPaste, true)
  return traceDispatch(view)
}

function classroomSingleLineCopy(state) {
  if (!classroomHierarchy || state.selection.ranges.length !== 1) return null
  const range = state.selection.main
  const line = state.doc.lineAt(range.from)
  if (range.to > line.to + 1) return null
  const prefix = classroomMarker(state, line)
  const kp = parseKPTag(line.text)
  const lineLimit = kp ? line.from + kp.from : line.to
  const start = Math.max(range.empty ? line.from : range.from, line.from + (prefix?.length ?? 0))
  const end = Math.min(range.empty ? lineLimit : Math.min(range.to, lineLimit), lineLimit)
  return stripKPTags(state.sliceDoc(Math.min(start, end), end))
}

const classroomCopy = Prec.highest(EditorView.domEventHandlers({
  copy(event, view) {
    const text = classroomSingleLineCopy(view.state)
    if (text == null || !event.clipboardData) return false
    event.clipboardData.setData("text/plain", text)
    event.preventDefault()
    return true
  }
}))

let lecturePresentation
let clickDiagnostics
window.immersive = {
  quickInput: configureQuickInput,
  setLessonInk(settings) {
    const wasBlocked = lessonInk.blocksEditing()
    lessonInk.configure(settings)
    const blocked = lessonInk.blocksEditing()
    if (editor && blocked !== wasBlocked) {
      if (blocked) editor.contentDOM.blur()
      editor.dispatch({effects: lessonInkEditing.reconfigure(lessonInkInputExtensions(blocked))})
      structuredLecture.ink(blocked)
    }
  },
  requestMenu(x, y) {
    if (!editor || lessonInk.blocksEditing()) return
    const target = captureInsertionTarget()
    const {doc, selection} = editor.state
    const text = selection.ranges.map(range => doc.sliceString(range.from, range.to)).join("\n")
    const line = doc.lineAt(selection.main.head).number
    const clickedRow = document.elementFromPoint(x, y)?.closest(".cm-line")
    const clickedView = clickedRow && EditorView.findFromDOM(clickedRow)
    const clickedOffset = clickedView && clickedView.posAtCoords({x, y}, false)
    const motherLine = typeof clickedOffset === "number"
      ? doc.lineAt((clickedView.state.facet(mosaicSource)?.from() ?? 0) + clickedOffset).number : null
    send({kind: "menu", x, y, text, copyText: classroomSingleLineCopy(editor.state) ?? text, line, motherLine, ...target})
  },
  replaceLinesFromHost(startLine, endLine, text, sourceEpoch) {
    if (!editor || epoch !== sourceEpoch) return
    const {doc} = editor.state
    const s = Math.max(1, Math.min(startLine, doc.lines))
    const e = Math.max(s, Math.min(endLine, doc.lines))
    const from = doc.line(s).from
    let to = doc.line(e).to
    if (!text && to < doc.length) to += 1
    if (!structuredLecture.focus()) editor.focus()
    editor.dispatch({
      changes: {from, to, insert: text},
      selection: {anchor: Math.min(from + text.length, editor.state.doc.length - (to - from) + text.length)},
      userEvent: "input.package", scrollIntoView: true
    })
  },
  insertLinesAfterFromHost(lineNumber, text, sourceEpoch) {
    if (!editor || epoch !== sourceEpoch || !text) return
    const {doc} = editor.state
    const row = Math.max(1, Math.min(lineNumber, doc.lines))
    const line = doc.line(row)
    const insert = "\n" + text
    if (!structuredLecture.focus()) editor.focus()
    editor.dispatch({
      changes: {from: line.to, to: line.to, insert},
      selection: {anchor: line.to + insert.length},
      userEvent: "input.package", scrollIntoView: true
    })
  },
  setKnowledgePoint(level, sourceEpoch, useMenu = false) {
    if (!editor || !classroomHierarchy || epoch !== sourceEpoch) return
    const selectionOverride = useMenu && menuSelection && menuSelection.doc === editor.state.doc
      ? menuSelection.selection.main : null
    if (useMenu) menuSelection = undefined
    if (!structuredLecture.focus()) editor.focus()
    setKnowledgePointLevel(editor, level, {selectionOverride, toggle: level >= 0})
  },
  insertFromHost(text, sourceEpoch, useMenu = false, image = false) {
    if (!editor || epoch !== sourceEpoch) return
    if (useMenu && (!menuSelection || menuSelection.doc !== editor.state.doc)) return
    const selection = useMenu ? menuSelection.selection : editor.state.selection
    menuSelection = undefined
    const state = editor.state
    if (!structuredLecture.focus()) editor.focus()
    if (image) {
      const {from, to} = selection.main
      const line = state.doc.lineAt(to)
      let hierarchyLine = line
      if (classroomHierarchy) {
        while (!hierarchyLine.text.trim() && hierarchyLine.number > 1) {
          hierarchyLine = state.doc.line(hierarchyLine.number - 1)
        }
      }
      const prefix = classroomHierarchy
        ? (classroomContinuationPrefix(state, hierarchyLine, isProtectedH3) || "- ")
        : singleListTableActive ? "- " : ""
      const kp = classroomHierarchy ? parseKPTag(line.text) : null
      if (kp) {
        const kpStart = line.from + kp.from
        const clampedFrom = Math.min(from, kpStart)
        const clampedTo = Math.min(to, kpStart)
        if (clampedTo >= kpStart) {
          const insert = text + kp.raw + "\n" + prefix
          editor.dispatch({
            changes: {from: clampedFrom, to: line.to, insert},
            selection: {anchor: clampedFrom + insert.length},
            userEvent: "input.image"
          })
          return
        }
        editor.dispatch({
          changes: {from: clampedFrom, to: clampedTo, insert: text},
          selection: {anchor: clampedFrom + text.length},
          userEvent: "input.image"
        })
        return
      }
      const insert = to === line.to ? text + "\n" + prefix : text
      editor.dispatch({changes: {from, to, insert}, selection: {anchor: from + insert.length}, userEvent: "input.image"})
      return
    }
    const changes = selection.ranges.map(({from, to}) => ({from, to, insert: text}))
    const changeSet = state.changes(changes)
    const cursors = selection.ranges.map(range => EditorSelection.cursor(changeSet.mapPos(range.to, 1)))
    editor.dispatch({changes: changeSet, selection: EditorSelection.create(cursors, selection.mainIndex),
      userEvent: text ? "input.paste" : "delete.cut"})
  },
  requestImagePaste() {
    if (editor && host && !lessonInk.blocksEditing()) send({kind: "pasteImage", ...captureInsertionTarget()})
  },
  insertAtTarget(text, sourceEpoch, token, image, mainOnly = false) {
    if (menuSelection?.token !== token) return
    if (mainOnly) menuSelection.selection = EditorSelection.create([menuSelection.selection.main])
    window.immersive.insertFromHost(text, sourceEpoch, true, image)
  },
  lessonInsertionLine() {
    return editor && hasLessonInsertionPosition ? editor.state.doc.lineAt(editor.state.selection.main.head).number : null
  },
  open(text, nextEpoch, line, bundledDiagramURL, nativeMenu = false, requiresH3ForImages = false, lessonMode = false, protectedRows = [], inset = 0, singleListTableMode = false, modeName = "") {
    const wasOpen = Boolean(editor)
    classroomHierarchy = lessonMode
    singleListTableActive = singleListTableMode
    perf.configure({
      enabled: classroomHierarchy,
      mode: modeName || (classroomHierarchy ? "上课/教案" : singleListTableMode ? "表格" : "沉浸"),
      epoch: nextEpoch,
      presentation: "linear",
      sender: payload => send(payload),
      rootState: () => editor?.state ?? null,
      lastReuse: lastOrdinaryReuseInfo
    })
    exposePerfDiagnosticsForTesting()
    hasLessonInsertionPosition = false
    document.documentElement.classList.toggle("md-lecture-editor", lessonMode)
    document.documentElement.classList.toggle("md-singlelist-table", singleListTableMode)
    diagramURL = bundledDiagramURL
    epoch = nextEpoch
    lastScrollLine = undefined
    lastScrollInset = undefined
    lastKPBadgeDiagKey = ""
    lastHostEmptyKey = ""
    protectedFocusState = {
      row: 0, h3: false, kp: "-", kind: "",
      enteredBody: "", enteredText: "",
      isEmpty: false, alertOpen: false, suppressingLeave: false
    }
    menuSelection = undefined
    openingViewport = {line, inset}
    clearActiveReveal()
    removeScrollThumb?.()
    lessonInk.detach()
    editor?.destroy()
    let restoreSelectionBackground
    editor = new EditorView({
      doc: text,
      parent: document.querySelector("main"),
      extensions: [
        EditorState.lineSeparator.of("\n"),
        lessonInkEditing.of(lessonInkInputExtensions(lessonInk.blocksEditing())),
        singleListTableMode ? [
          protectedTableHeaderOffsets.init(state => singleListTableHeaderOffsets(state.doc)),
          singleListTableProtection,
          Prec.highest(keymap.of([
            {key: "Enter", run: view => tableEnter(view, isProtectedTableHeader),
             shift: view => tableEnter(view, isProtectedTableHeader)},
            {key: "Mod-Enter", run: view => tableEnter(view, isProtectedTableHeader)},
            {key: "Backspace", run: deleteTableLine}
          ])),
          Prec.highest(EditorView.domEventHandlers({
            beforeinput(event, view) {
              return event.cancelable && event.inputType === "deleteContentBackward" && deleteTableLine(view)
            }
          })),
          EditorView.domEventObservers({
            blur(_event, view) {
              normalizeTableParagraphs(view, new Set(view.state.field(protectedTableHeaderOffsets, false) ?? []))
            }
          })
        ] : [],
        classroomHierarchy ? [
          protectedH3Offsets.init(state => offsetsForProtectedH3Rows(state.doc, protectedRows)),
          protectKnowledgePoints(),
          protectClassroomHierarchy(isProtectedDeletionRow, row => notifyProtectedDeletionBlocked(row)),
          protectedDiagExtension,
          Prec.highest(keymap.of([
            {key: "Enter", run: view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
              const info = inspectProtectedLine(view.state, row)
              if (info) triggerProtectedEmptyAlert(view, row, info.kind)
            }),
             shift: view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
              const info = inspectProtectedLine(view.state, row)
              if (info) triggerProtectedEmptyAlert(view, row, info.kind)
            })},
            {key: "Mod-Enter", run: view => classroomEnter(view, isProtectedH3, isProtectedDeletionRow, row => {
              const info = inspectProtectedLine(view.state, row)
              if (info) triggerProtectedEmptyAlert(view, row, info.kind)
            })},
            {key: "ArrowLeft", run: classroomLeft}
          ])),
          Prec.highest(keymap.of([{key: "Backspace", run: deleteClassroomLine}])),
          Prec.highest(EditorView.domEventHandlers({
            beforeinput(event, view) {
              return event.cancelable && event.inputType === "deleteContentBackward" && deleteClassroomLine(view)
            }
          })),
          EditorView.domEventObservers({
            compositionstart(_event, view) {
              clearTimeout(restoreSelectionBackground)
              view.dom.classList.add("md-ime-composing")
            },
            compositionend(_event, view) {
              clearTimeout(restoreSelectionBackground)
              restoreSelectionBackground = setTimeout(() => {
                view.dom.classList.remove("md-ime-composing")
                if (view === editor) {
                  perf.measureExternal("imeRefreshPreview", () => {
                    view.dispatch({effects: refreshPreviewDecorations.of(null)})
                  })
                }
              }, 60)
            },
            blur(_event, view) {
              clearTimeout(restoreSelectionBackground)
              view.dom.classList.remove("md-ime-composing")
              normalizeClassroomParagraphs(view, false, true)
            }
          })
        ] : [],
        basicSetup,
        highlightSpecialChars({specialChars: /[\u0000-\u0008\u000a-\u001f\u007f-\u009f\u00ad\u061c\u200e\u200f\u2028\u2029\u202d\u202e\u2066\u2067\u2069\ufeff\ufff9-\ufffc]/gu}),
        singleListTableMode ? [] : trackOrdinaryEdit,
        markdown({extensions: [GFM, formula, teachingInline, {remove: ["IndentedCode"]},
          singleListTableMode ? [] : ordinaryReuse]}),
        EditorView.lineWrapping, headingsFold, keymap.of([
          {
            key: "Tab",
            run: hierarchyTab(false, {
              classroom: classroomHierarchy,
              minHeadingLevel: singleListTableMode ? 3 : 1,
              isProtectedH3Line: (row, state) => isProtectedH3(state, row),
              onProtectedBatchBlocked: () => send({kind: "protectedH3TabBlocked", epoch})
            }),
            shift: hierarchyTab(true, {
              classroom: classroomHierarchy,
              minHeadingLevel: singleListTableMode ? 3 : 1,
              isProtectedH3Line: (row, state) => isProtectedH3(state, row),
              onProtectedBatchBlocked: () => send({kind: "protectedH3TabBlocked", epoch})
            })
          },
          ...foldKeymap
        ]),
        EditorView.domEventHandlers({
          keydown(event, view) {
            if (handleKnowledgePointShortcut(event, view, false)) return true
            if (!event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || event.isComposing) return false
            const key = event.key.toLowerCase()
            if (key === markdownShortcuts.plain) {
              if (classroomHierarchy || singleListTableActive) {
                event.preventDefault()
                return true
              }
              return usePlainBody(view, false, row => isProtectedH3(view.state, row))
            }
            if (key === markdownShortcuts.continue) return continueOrdinal(view, nextNumberedPrefix, classroomHierarchy)
            if (classroomHierarchy && key === markdownShortcuts.comment) return useComment(view, isProtectedH3)
            return false
          }
        }),
        nativeSearch, preview, followLink, quickInput, protectImageLinks, stableMouseSelection, typingScroll, classroomCopy,
        EditorView.domEventObservers({
          scroll: scheduleScroll,
          compositionend(_event, view) {
            const revision = inputRevision
            setTimeout(() => {
              if (editor === view && !view.composing && inputRevision === revision) {
                perf.measureExternal("compositionEnd", () => {
                  finishQuickInputComposition(view)
                  if (classroomHierarchy) normalizeClassroomParagraphs(view, false, true)
                  else if (singleListTableActive) {
                    normalizeTableParagraphs(view, new Set(view.state.field(protectedTableHeaderOffsets, false) ?? []))
                  }
                })
              }
            }, 60)
          }
        }),
        nativeMenu ? EditorView.editorAttributes.of({class: "md-scroll-thumb-enabled"}) : [],
        EditorView.contentAttributes.of({"aria-label": "Markdown 沉浸编辑", spellcheck: "false"}),
        EditorView.updateListener.of(update => {
          structuredLecture.update(update)
          if (classroomHierarchy && host) {
            const isHierarchy = update.transactions.some(tr => tr.isUserEvent("input.hierarchy"))
            const now = performance.now()
            if (isHierarchy || now - lastHierarchyDiagTime < 1500) {
              const unfolded = update.transactions.some(tr => tr.effects.some(effect => effect.is(unfoldEffect)))
              const foldedBefore = countFoldedRanges(update.startState)
              const foldedAfter = countFoldedRanges(update.state)
              if (isHierarchy) {
                lastHierarchyDiagTime = now
                const row = update.state.doc.lineAt(update.state.selection.main.head)
                const reuse = lastOrdinaryReuseInfo()
                const gutter = countFoldGutterSpans(update.view)
                const scrollTop = Math.round(update.view.scrollDOM.scrollTop)
                send({
                  kind: "hierarchyDiag", epoch, event: "tab",
                  line: row.number, prefix: row.text.slice(0, 14),
                  docLen: update.state.doc.length,
                  foldedBefore, foldedAfter, unfolded, gutter, scrollTop,
                  reuseHit: reuse.hit, reuseBranch: reuse.branch, reuseReason: reuse.reason,
                  reuseMs: reuse.ms, reuseWin: reuse.windowLen,
                  ensured: lastPreviewInfo.ensured, treeLen: lastPreviewInfo.treeLen,
                  viewportTo: lastPreviewInfo.viewportTo, previewMs: lastPreviewInfo.ms,
                  keptStale: lastPreviewInfo.keptStale
                })
              } else if (foldedBefore !== foldedAfter || unfolded ||
                  (!update.docChanged && syntaxTree(update.startState) !== syntaxTree(update.state))) {
                send({
                  kind: "hierarchyDiag", epoch,
                  event: unfolded || foldedBefore !== foldedAfter ? "foldChange" : "bgTree",
                  line: update.state.doc.lineAt(update.state.selection.main.head).number,
                  prefix: "", docLen: update.state.doc.length,
                  foldedBefore, foldedAfter, unfolded,
                  gutter: countFoldGutterSpans(update.view),
                  scrollTop: Math.round(update.view.scrollDOM.scrollTop),
                  reuseHit: false, reuseBranch: "-", reuseReason: "-",
                  reuseMs: 0, reuseWin: 0,
                  ensured: lastPreviewInfo.ensured, treeLen: syntaxTree(update.state).length,
                  viewportTo: update.view.viewport.to, previewMs: lastPreviewInfo.ms,
                  keptStale: lastPreviewInfo.keptStale
                })
              }
            }
          }
          if (activeReveal && (update.docChanged || update.selectionSet)) {
            if (!activeReveal.isValid()) clearActiveReveal()
          } else if (activeReveal && syntaxTree(update.startState) !== syntaxTree(update.state)) {
            activeReveal.recheck()
          }
          if (classroomHierarchy && update.transactions.some(tr => tr.isUserEvent("select") || tr.isUserEvent("input"))) {
            hasLessonInsertionPosition = true
          }
          if ((update.docChanged || update.selectionSet) &&
              !update.transactions.some(tr => tr.isUserEvent("input.type.compose"))) inputRevision++
          if (update.docChanged && !update.transactions.some(tr => tr.annotation(remote))) {
            const changes = []
            update.changes.iterChanges((from, to, _a, _b, insert) => changes.push([from, to, insert.toString()]))
            perf.measure("sendEdit", () => send({kind: "edit", epoch, changes}))
          }
          if (update.viewportChanged) scheduleScroll()
        })
      ]
    })
    traceDispatch(editor)
    if (wasOpen && lessonMode && host) {
      send({
        kind: "hierarchyDiag", epoch, event: "jsReopen",
        line: line + 1, prefix: "", docLen: text.length,
        foldedBefore: -1, foldedAfter: 0, unfolded: false, gutter: 0, scrollTop: 0,
        reuseHit: false, reuseBranch: "-", reuseReason: "window.immersive.open",
        reuseMs: 0, reuseWin: 0, ensured: false, treeLen: 0, viewportTo: 0, previewMs: 0, keptStale: false
      })
    }
    if (classroomHierarchy) {
      normalizeClassroomParagraphs(editor)
      editor.dispatch({selection: editor.state.selection})
    }
    removeScrollThumb = nativeMenu ? installScrollThumb(editor) : null
    if (nativeMenu) {
      const preventSelectionChange = event => {
        if (event.button === 2 || (event.button === 0 && event.ctrlKey)) {
          event.preventDefault()
          event.stopImmediatePropagation()
        }
      }
      editor.dom.addEventListener("pointerdown", preventSelectionChange, true)
      editor.dom.addEventListener("mousedown", preventSelectionChange, true)
      editor.dom.addEventListener("contextmenu", event => {
        event.preventDefault()
        event.stopImmediatePropagation()
        window.immersive.requestMenu(event.clientX, event.clientY)
      }, true)
    }
    lessonInk.attach(editor.scrollDOM)
    structuredLecture.mount(editor)
    editor.dom.addEventListener("keydown", event => {
      if (event.key === "Escape") {
        if (lessonInk.blocksEditing()) {
          event.preventDefault()
          lessonInk.onEscape()
        } else if (editor.hasFocus) {
          event.preventDefault()
          editor.contentDOM.blur()
        }
      }
    }, true)
    classroomClipboardPaste = event => {
      if (!host || lessonInk.blocksEditing()) return
      const item = [...(event.clipboardData?.items ?? [])].find(item => item.type.startsWith("image/"))
      const pasted = !item && requiresH3ForImages ? event.clipboardData?.getData("text/plain") : ""
      if (!item && !/!\[|<img\b/i.test(pasted || "")) return
      event.preventDefault()
      event.stopImmediatePropagation()
      const target = captureInsertionTarget()
      if (!item) {
        send({kind: "pasteImageText", text: pasted, ...target})
      } else if (nativeMenu) {
        send({kind: "pasteImage", ...target})
      } else {
        const file = item.getAsFile()
        if (!file || file.size > 16 * 1024 * 1024) return
        const reader = new FileReader()
        reader.onload = () => {
          if (epoch === target.epoch && menuSelection?.token === target.token && menuSelection.doc === editor.state.doc &&
              typeof reader.result === "string") {
            send({kind: "pasteImage", image: reader.result.split(",", 2)[1], ...target})
          }
        }
        reader.readAsDataURL(file)
      }
    }
    editor.dom.addEventListener("paste", classroomClipboardPaste, true)
    const start = editor.state.doc.line(Math.min(Math.max(1, line + 1), editor.state.doc.lines)).from
    if (line > 0 || inset > 0) {
      editor.dispatch({effects: EditorView.scrollIntoView(start, {y: "start", yMargin: -inset})})
    }
    structuredLecture.setMode(classroomHierarchy ? lecturePresentation : undefined, start, lessonInk.blocksEditing())
    const openedEditor = editor
    requestAnimationFrame(() => {
      if (editor !== openedEditor || !openingViewport) return
      if (structuredLecture.isReading && (line > 0 || inset !== 0)) {
        structuredLecture.restoreViewport(start, inset)
      }
      openingViewport = undefined
      scheduleScroll()
    })
  },
  style(properties, dark, lineNumbers = true, prefixes = []) {
    document.documentElement.classList.toggle("hide-line-numbers", !lineNumbers)
    document.documentElement.classList.toggle("dark", dark)
    const indicator = properties["--lecture-edit-indicator"]
    structuredLecture.configure(properties)
    document.documentElement.classList.toggle("md-editor-indicator-off", indicator === "off")
    document.documentElement.classList.toggle("md-editor-indicator-wash", indicator === "wash")
    const nextGeometry = JSON.stringify(Object.entries(properties).filter(([key]) =>
      key.startsWith("--layout-") || key.startsWith("--lecture-") || key.startsWith("--md-image-") ||
      key.endsWith("-size") || key.endsWith("-font")).sort(([a], [b]) => a.localeCompare(b)))
    const geometryChanged = geometry !== nextGeometry
    const anchor = editor && !openingViewport && geometryChanged ? editor.scrollSnapshot() : null
    geometry = nextGeometry
    const css = document.documentElement.style
    for (let i = css.length - 1; i >= 0; i--) {
      const key = css.item(i)
      if (key.startsWith("--")) css.removeProperty(key)
    }
    for (const [key, value] of Object.entries(properties))
      document.documentElement.style.setProperty(key, value)
    const levels = new Set(Object.entries(properties).flatMap(([key, value]) => {
      const match = /^--layout-(\d+)-highlight$/.exec(key)
      return match && value !== "transparent" ? [Number(match[1])] : []
    }))
    const highlightsChanged = levels.size !== highlightedLevels.size || [...levels].some(level => !highlightedLevels.has(level))
    const prefixesChanged = prefixes.length !== levelPrefixes.length ||
      prefixes.some((prefix, index) => prefix.some((part, slot) => part !== levelPrefixes[index]?.[slot]))
    highlightedLevels = levels
    levelPrefixes = prefixes
    if (geometryChanged || prefixesChanged) prefixWidths.clear()
    const nextLevels = new Map()
    for (let level = 1; level <= 12; level++) {
      const rule = Boolean(properties["--lecture-rule-" + level])
      const region = properties["--lecture-region-" + level]
      const start = properties["--lecture-region-start-" + level] || "current"
      const endLevel = Number(properties["--lecture-region-end-" + level]) || 0
      if (rule || region) nextLevels.set(level, {rule, region, start, endLevel})
    }
    const regionsChanged = nextLevels.size !== lectureDecorationLevels.size ||
      [...nextLevels].some(([level, {rule, region, start, endLevel}]) => {
        const previous = lectureDecorationLevels.get(level)
        return !previous || previous.rule !== rule || previous.region !== region ||
          previous.start !== start || previous.endLevel !== endLevel
      })
    if (regionsChanged) lectureDecorationLevels = nextLevels
    document.documentElement.classList.toggle("md-lecture-bounded", Boolean(properties["--lecture-width"]))
    document.documentElement.classList.toggle("md-lecture-number-style", Boolean(properties["--lecture-number-size"]))
    const nextKPShow = properties["--kp-show-editor"] !== "0"
    const nextKPShape = properties["--kp-badge-shape"] || "pill"
    let nextKPLabels = ["0级", "1级", "2级", "3级", "4级"]
    if (properties["--kp-labels"]) {
      try {
        const bytes = Uint8Array.from(atob(properties["--kp-labels"]), ch => ch.charCodeAt(0))
        const decoded = JSON.parse(new TextDecoder().decode(bytes))
        if (Array.isArray(decoded) && decoded.length === 5) nextKPLabels = decoded.map((s, i) => String(s || (i + "级")))
      } catch {}
    }
    const kpChanged = nextKPShow !== kpShowInEditor || nextKPLabels.some((v, i) => v !== kpLabels[i])
    kpShowInEditor = nextKPShow
    kpLabels = nextKPLabels
    document.documentElement.dataset.kpShape = nextKPShape
    document.documentElement.classList.toggle("md-kp-hidden", !kpShowInEditor)
    lecturePresentation = properties["--lecture-presentation"]
    perf.setPresentation(lecturePresentation || "linear")
    const wasMosaic = structuredLecture.isReading
    const willBeMosaic = classroomHierarchy && lecturePresentation === "mosaic" && !lessonInk.blocksEditing()
    const effects = anchor ? [anchor] : []
    const refresh = highlightsChanged || prefixesChanged || kpChanged || classroomHierarchy && (regionsChanged || geometryChanged)
    if (refresh && !willBeMosaic) effects.push(refreshPreviewDecorations.of(null))
    if (effects.length) editor?.dispatch({effects})
    if (editor) {
      const line = openingViewport?.line ?? lastScrollLine
      const offset = line == null
        ? editor.state.selection.main.head : editor.state.doc.line(Math.min(line + 1, editor.state.doc.lines)).from
      structuredLecture.setMode(
        classroomHierarchy ? lecturePresentation : undefined, offset, lessonInk.blocksEditing()
      )
      if (refresh && wasMosaic) structuredLecture.refresh(refreshPreviewDecorations.of(null))
    }
    editor?.requestMeasure()
  },
  reveal(offset, start, end) {
    if (!editor) return
    clearActiveReveal()
    const anchor = Math.min(Math.max(0, offset), editor.state.doc.length)
    const generation = ++revealGeneration
    openingViewport = undefined
    if (structuredLecture.reveal(anchor, start, end)) return
    ensureSyntaxTree(editor.state, Math.min(editor.state.doc.length, anchor + 4096), 150)
    const effects = [updateSearch.of([start, end]), EditorView.scrollIntoView(anchor, {y: "center"})]
    foldedRanges(editor.state).between(anchor, anchor, (from, to) => effects.push(unfoldEffect.of({from, to})))
    editor.dispatch({
      selection: {anchor},
      effects
    })
    const revealedEditor = editor
    const revealedDocument = editor.state.doc
    const isValid = () =>
      editor === revealedEditor && generation === revealGeneration &&
      editor.state.doc === revealedDocument && editor.state.selection.main.head === anchor &&
      !structuredLecture.isReading
    let rafId = 0
    let framesRemaining = 8
    let stableFrames = 0
    const cancelOnUserInput = () => clearActiveReveal()
    const onMediaSettled = event => {
      if (event.target?.tagName === "IMG") recheck()
    }
    const scheduleFrame = () => {
      if (rafId || framesRemaining <= 0 || !isValid()) return
      framesRemaining--
      rafId = requestAnimationFrame(() => {
        rafId = 0
        if (!isValid()) { clearActiveReveal(); return }
        revealedEditor.requestMeasure({
          key: revealMeasureKey,
          read(view) {
            const scrollerRect = view.scrollDOM.getBoundingClientRect()
            if (scrollerRect.height <= 0) return {kind: "done"}
            const rect = view.coordsAtPos(anchor, 1)
            if (!rect) return {kind: "scrollIntoView"}
            const delta = (rect.top + rect.bottom - scrollerRect.top - scrollerRect.bottom) / 2
            const outOfView = rect.top < scrollerRect.top + 8 || rect.bottom > scrollerRect.bottom - 8
            if (!outOfView && Math.abs(delta) <= 24) return {kind: "centered"}
            const scroller = view.scrollDOM
            const atEdge = (delta < 0 && scroller.scrollTop <= 1) ||
              (delta > 0 && scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - 1)
            return atEdge ? {kind: "centered"} : {kind: "adjust", delta}
          },
          write(result, view) {
            if (!isValid()) { clearActiveReveal(); return }
            if (result.kind === "scrollIntoView") {
              stableFrames = 0
              view.dispatch({effects: EditorView.scrollIntoView(anchor, {y: "center"})})
              scheduleFrame()
            } else if (result.kind === "adjust") {
              stableFrames = 0
              view.scrollDOM.scrollTop = Math.max(0, view.scrollDOM.scrollTop + result.delta)
              scheduleFrame()
            } else if (result.kind === "centered") {
              stableFrames++
              if (stableFrames < 2 && framesRemaining > 0) scheduleFrame()
            }
          }
        })
      })
    }
    const recheck = () => {
      if (!isValid()) { clearActiveReveal(); return }
      stableFrames = 0
      framesRemaining = Math.max(framesRemaining, 3)
      scheduleFrame()
    }
    const dom = revealedEditor.dom
    const contentDOM = revealedEditor.contentDOM
    dom.addEventListener("wheel", cancelOnUserInput, {capture: true, passive: true})
    dom.addEventListener("pointerdown", cancelOnUserInput, {capture: true, passive: true})
    dom.addEventListener("touchstart", cancelOnUserInput, {capture: true, passive: true})
    dom.addEventListener("keydown", cancelOnUserInput, {capture: true, passive: true})
    contentDOM.addEventListener("load", onMediaSettled, true)
    contentDOM.addEventListener("error", onMediaSettled, true)
    const timer = setTimeout(() => clearActiveReveal(), 800)
    activeReveal = {
      isValid,
      recheck,
      cleanup() {
        if (rafId) { cancelAnimationFrame(rafId); rafId = 0 }
        clearTimeout(timer)
        dom.removeEventListener("wheel", cancelOnUserInput, true)
        dom.removeEventListener("pointerdown", cancelOnUserInput, true)
        dom.removeEventListener("touchstart", cancelOnUserInput, true)
        dom.removeEventListener("keydown", cancelOnUserInput, true)
        contentDOM.removeEventListener("load", onMediaSettled, true)
        contentDOM.removeEventListener("error", onMediaSettled, true)
      }
    }
    scheduleFrame()
  },
  highlight(from, to) {
    if (!structuredLecture.highlight(from, to)) editor?.dispatch({effects: updateSearch.of([from, to])})
  },
  shortcuts(keys) { markdownShortcuts = keys },
  setProtectedH3Lines(lines, source, sourceEpoch) {
    perf.measureExternal("setProtectedH3Lines", () => {
      if (classroomHierarchy && editor && sourceEpoch === epoch &&
          editor.state.doc.toString() === source.replace(/\r\n?/g, "\n")) {
        editor.dispatch({effects: setProtectedH3Rows.of(lines)})
      }
    })
  },
  resolveProtectedEmpty(action, sourceEpoch) {
    if (!classroomHierarchy || !editor || sourceEpoch !== epoch) return
    protectedFocusState.alertOpen = false
    if (action === "restore") {
      restoreProtectedEmptyRow(editor, "alertRestore")
      editor.focus()
      return
    }
    if (protectedFocusState.row >= 1 && protectedFocusState.row <= editor.state.doc.lines) {
      focusProtectedRow(editor, protectedFocusState.row)
    } else {
      editor.focus()
    }
  },
  flushPerf() {
    return flushPerfDiagnostics(true)
  },
  prepareExport() {
    document.documentElement.classList.add("md-export-mode")
    if (structuredLecture.isReading) {
      structuredLecture.setMode(undefined, 0, false)
    }
    if (!editor) return {width: 0, height: 0, complete: false}
    ensureSyntaxTree(editor.state, editor.state.doc.length, 5000)
    editor.dispatch({effects: refreshPreviewDecorations.of(null)})
    editor.requestMeasure()
    if (typeof editor.measure === "function") {
      editor.measure(true)
    }
    const root = editor.contentDOM
    const rect = root.getBoundingClientRect()
    const totalHeight = Math.ceil(Math.max(
      editor.contentHeight + 32,
      rect.height + 24
    ))
    const totalWidth = Math.ceil(Math.max(document.documentElement.clientWidth, rect.width, 1))
    const complete = editor.viewport.from === 0 && editor.viewport.to >= editor.state.doc.length
    window.__ateachingExportRafCount = window.__ateachingExportRafCount || 0
    if (typeof requestAnimationFrame === "function") {
      requestAnimationFrame(() => { window.__ateachingExportRafCount += 1 })
    }
    return {
      width: totalWidth,
      height: totalHeight,
      complete,
      vpFrom: editor.viewport.from,
      vpTo: editor.viewport.to,
      docLen: editor.state.doc.length,
      contentH: Math.ceil(editor.contentHeight),
      rectH: Math.ceil(rect.height),
      scrollH: Math.ceil(editor.scrollDOM.clientHeight),
      winH: window.innerHeight,
      vis: document.visibilityState || "unknown",
      raf: window.__ateachingExportRafCount
    }
  },
  freezeExportDOM() {
    if (!editor) return false
    const editorDOM = editor.dom
    const parent = editorDOM.parentNode
    if (!parent) return false
    const clone = editorDOM.cloneNode(true)
    clone.querySelectorAll(".cm-cursorLayer, .cm-selectionLayer, .cm-announce").forEach(node => node.remove())
    clone.querySelectorAll("[contenteditable]").forEach(node => node.removeAttribute("contenteditable"))
    clone.style.height = "auto"
    clone.style.overflow = "visible"
    const scroller = clone.querySelector(".cm-scroller")
    if (scroller) {
      scroller.style.height = "auto"
      scroller.style.overflow = "visible"
    }
    editor.destroy()
    editor = null
    parent.replaceChildren(clone)
    document.documentElement.style.height = "auto"
    document.documentElement.style.overflow = "auto"
    document.body.style.height = "auto"
    document.body.style.overflow = "auto"
    return true
  },
  exportPageRects(pageContentHeight) {
    const maxH = Math.max(120, Number(pageContentHeight) || 1000)
    const scrollY = window.scrollY || 0
    const lines = Array.from(document.querySelectorAll(".cm-content > .cm-line, .cm-content > .cm-widgetBuffer, .cm-content > div"))
      .filter(el => el.classList.contains("cm-line") || el.classList.contains("md-table-wrap") || el.classList.contains("md-diagram") || el.classList.contains("md-math-block"))
    const contentEl = editor?.contentDOM || document.querySelector(".cm-content")
    const contentRect = contentEl?.getBoundingClientRect()
    const totalHeight = Math.ceil(Math.max(
      contentRect ? contentRect.height + 24 : 0,
      editor ? editor.contentHeight + 32 : 0
    ))
    const background = getComputedStyle(document.body).backgroundColor || "rgb(255, 255, 255)"
    if (!lines.length || totalHeight <= maxH) {
      return {pages: [{y: 0, height: Math.max(1, totalHeight)}], totalHeight, background}
    }
    const items = []
    for (const el of lines) {
      const r = el.getBoundingClientRect()
      if (r.height <= 0) continue
      const top = Math.max(0, r.top + scrollY)
      const bottom = Math.max(top, r.bottom + scrollY)
      const isHeading = !!(el.querySelector(".md-h1, .md-h2, .md-h3, .md-h4, .md-h5, .md-h6") ||
        /\bmd-h[1-6]\b/.test(el.className))
      items.push({top, bottom, height: bottom - top, isHeading})
    }
    items.sort((a, b) => a.top - b.top)
    if (!items.length) {
      return {pages: [{y: 0, height: Math.max(1, totalHeight)}], totalHeight, background}
    }
    const pages = []
    let pageStart = 0
    let lastEnd = 0
    let lastItemWasHeading = false
    let lastHeadingTop = 0
    for (let i = 0; i < items.length; i++) {
      const item = items[i]
      if (item.bottom - pageStart > maxH && lastEnd > pageStart) {
        let breakY = item.top
        if (lastItemWasHeading && lastHeadingTop > pageStart + maxH * 0.25) {
          breakY = lastHeadingTop
        }
        const h = Math.max(1, Math.ceil(breakY - pageStart))
        pages.push({y: Math.floor(pageStart), height: h})
        pageStart = breakY
      }
      if (item.bottom - pageStart > maxH) {
        // Oversized single block (e.g., very tall image/table): slice cleanly
        let cursor = pageStart
        while (item.bottom - cursor > maxH) {
          pages.push({y: Math.floor(cursor), height: Math.ceil(maxH)})
          cursor += maxH
        }
        pageStart = cursor
      }
      lastEnd = Math.max(lastEnd, item.bottom)
      if (item.isHeading) {
        lastItemWasHeading = true
        lastHeadingTop = item.top
      } else {
        lastItemWasHeading = false
      }
    }
    const finalBottom = Math.ceil(lastEnd + 16)
    if (finalBottom > pageStart) {
      pages.push({y: Math.floor(pageStart), height: Math.ceil(Math.min(maxH, finalBottom - pageStart))})
    }
    return {pages, totalHeight: finalBottom, background}
  }
}
window.addEventListener("error", event => {
  send({
    kind: "sourceDiag", epoch, reason: "jsError",
    docLen: editor?.state.doc.length ?? 0, prevCount: -1, curCount: -1, sel: [0, 0],
    detail: String(event.message || event.error || "unknown") + " @" + (event.lineno ?? 0) + ":" + (event.colno ?? 0)
  })
})
window.addEventListener("unhandledrejection", event => {
  send({
    kind: "sourceDiag", epoch, reason: "jsRejection",
    docLen: editor?.state.doc.length ?? 0, prevCount: -1, curCount: -1, sel: [0, 0],
    detail: String(event.reason || "unknown")
  })
})
send({kind: "ready"})
