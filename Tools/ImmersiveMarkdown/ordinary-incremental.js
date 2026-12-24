import {EditorState} from "@codemirror/state"
import {language, ParseContext, syntaxTree} from "@codemirror/language"
import {Tree} from "@lezer/common"

// Only reuse blocks whose content cannot introduce Markdown delimiters.
// All cache keys are immutable CodeMirror documents or Lezer subtrees.
const replacements = new WeakMap()
let lastReuseInfo = {hit: false, branch: "none", reason: "init", ms: 0, windowLen: 0}

export function lastOrdinaryReuseInfo() { return lastReuseInfo }

const textRun = /^[\p{L}\p{N}，。？！、；：“”‘’（）]+$/u
const simpleText = /^[\p{L}\p{N}，。？！、；：“”‘’（） .,?!;\n]+$/u
const plainDocuments = new WeakSet()

// A run of ordinary lines has exactly one paragraph. Its outer blank lines
// are not part of the paragraph. Use the configured parser's own node types.
function plainDocument(doc, template) {
  if (!simpleText.test(doc.sliceString(0, 1024))) return null
  const source = doc.toString()
  if (!simpleText.test(source) || /(^|[ \n]) |\d\.|www\./i.test(source)) return null
  const first = source.search(/[^\n]/)
  if (first < 0 || source.indexOf("\n\n", first) >= 0) return null
  const end = source.endsWith("\n") ? source.length - 1 : source.length
  return makePlainTree(template, first, end, doc.length)
}

function makePlainTree(template, first, end, length) {
  const block = template.children[0]
  const paragraph = new Tree(block.type, [], [], end - first, block.propValues)
  const tree = new Tree(template.type, [paragraph], [first], length, template.propValues)
  plainDocuments.add(tree)
  return tree
}

function changePlainTree(tree, doc, from, to, insert) {
  if (insert.length && !simpleText.test(insert)) return null
  const delta = insert.length - (to - from)
  const first = tree.positions[0], end = first + tree.children[0].length
  if (!insert && (to <= first || from >= end)) {
    const offset = to <= first ? delta : 0
    return makePlainTree(tree, first + offset, end + offset, doc.length + delta)
  }
  if (from < first || to > end || insert.includes("\n\n")) return null
  // Only the two seams can introduce a new paragraph boundary.
  const left = doc.sliceString(Math.max(first, from - 1), from)
  const right = doc.sliceString(to, Math.min(end, to + 1))
  const seam = left + insert + right
  if (seam.includes("\n\n") || seam.includes("  ")) return null
  const context = doc.sliceString(Math.max(first, from - 4), from) + insert + doc.sliceString(to, Math.min(end, to + 4))
  if (/\d\.|www\.|\n \n/i.test(context)) return null
  if (to + 4 >= end && context.endsWith("\n ")) return null
  if (from === first && seam.startsWith(" ") &&
      (doc.lineAt(first).from !== first || (insert + doc.sliceString(to, to + 2)).startsWith(" \n"))) return null
  const start = from === first && /^[ \n]/.test(seam) ? first + 1 : first
  const finish = end + delta - (to === end && seam.endsWith("\n") ? 1 : 0)
  return finish > start ? makePlainTree(tree, start, finish, doc.length + delta) : null
}

// A heading or an inline formula before a long prose run must not force
// rescanning that run on every edit. Keep complete inline nodes before it.
const proseStarts = new WeakMap()
const continuedProse = new WeakMap()

// Deleting a star can briefly turn "**" into a list marker. Grow only
// the rightmost paragraph and its containers through the verified prose.
function extendLastParagraph(node, base, boundary, extra) {
  if (!(node instanceof Tree)) return null
  const last = node.children.at(-1)
  if (node.type.name === "Paragraph") {
    if (base > boundary || (last && base + node.positions.at(-1) + last.length > boundary)) return null
    return new Tree(node.type, node.children, node.positions, node.length + extra, node.propValues)
  }
  if (!["BulletList", "OrderedList", "ListItem"].includes(node.type.name) ||
      !last || node.positions.at(-1) + last.length !== node.length) return null
  const child = extendLastParagraph(last, base + node.positions.at(-1), boundary, extra)
  if (!child) return null
  const children = node.children.slice()
  children[children.length - 1] = child
  return new Tree(node.type, children, node.positions, node.length + extra, node.propValues)
}

// Include one unchanged line of plain text after the edit. It must remain
// part of the final paragraph and outside all inline markup.
function reparseLead(tree, tr, first, delta) {
  if (first > 4096) return null
  const doc = tr.newDoc
  const boundary = first + delta
  let line = doc.lineAt(boundary)
  if (line.to > 8192 || line.to === doc.length || line.to === boundary) return null
  const parser = tr.startState.facet(language).parser
  const oldEnd = tree.positions.at(-1) + tree.children.at(-1).length
  for (let attempt = 0; attempt < 2; attempt++) {
    const proseBoundary = attempt === 0 ? boundary : line.from
    const text = doc.sliceString(0, line.to)
    const local = parser.parse(text)
    const last = local.children.at(-1)
    const base = local.positions.at(-1)
    if (last && base + last.length === text.length) {
      const next = extendLastParagraph(last, base, proseBoundary, oldEnd + delta - text.length)
      if (next) {
        const nextStart = line.from === proseBoundary ? proseBoundary : line.to + 1
        if (next.type.name === "Paragraph") proseStarts.set(next, nextStart - base)
        const children = local.children.slice()
        children[children.length - 1] = next
        const result = new Tree(local.type, children, local.positions, doc.length, local.propValues)
        if (next.type.name !== "Paragraph") continuedProse.set(result, nextStart)
        return result
      }
    }
    if (attempt === 0 && line.from < boundary && line.to + 1 < doc.length) {
      line = doc.lineAt(line.to + 1)
      if (line.to > 8192 || line.to === doc.length) return null
    } else {
      return null
    }
  }
  return null
}

function proseTail(tree, tr, from, to, inserted) {
  const {doc} = tr.startState
  if (tree.length !== doc.length || tree.children.length > 64) return null
  const continuation = continuedProse.get(tree)
  if (continuation && to <= continuation && from < continuation) {
    return reparseLead(tree, tr, continuation, inserted.length - (to - from))
  }
  const paragraph = tree.children.at(-1)
  if (!(paragraph instanceof Tree) || paragraph.type.name !== "Paragraph" || paragraph.length < 4096) return null
  const base = tree.positions.at(-1)
  const end = base + paragraph.length
  if (inserted.length > 256) return null
  const cachedOffset = proseStarts.get(paragraph)
  let first = base + (cachedOffset ?? 0)
  if (cachedOffset === undefined) {
    const last = paragraph.children.at(-1)
    const markEnd = last ? base + paragraph.positions.at(-1) + last.length : base
    first = last ? doc.lineAt(markEnd).to + 1 : base
    if (first >= end || doc.lineAt(first).from !== first) return null
    const tail = doc.sliceString(first, end)
    if (!simpleText.test(tail) || /(^|[ \n]) |\d\.|www\./i.test(tail)) return null
    proseStarts.set(paragraph, first - base)
  }
  if (to <= first && from < first) {
    return reparseLead(tree, tr, first, inserted.length - (to - from))
  }
  if (from < first && to > first && to < end) {
    return reparseLead(tree, tr, to, inserted.length - (to - from))
  }
  if (from === first && to < end && doc.sliceString(to, to + 1) === "\n") {
    return reparseLead(tree, tr, to + 1, inserted.length - (to - from))
  }
  if (inserted && !simpleText.test(inserted)) return null
  if (from < first || (to > end && (from < end || inserted))) return null
  const delta = inserted.length - (to - from)
  const before = doc.sliceString(Math.max(first, from - 4), from)
  const after = doc.sliceString(to, Math.min(end, to + 4))
  const context = before + inserted + after
  if (/\n\n|[ \n] |\d\.|www\./i.test(context) || (!before && /^[ \n]/.test(context))) return null
  let nextEnd = end
  if (to <= end) {
    nextEnd += delta
    if (to === end && context.endsWith("\n")) nextEnd--
  }
  if (nextEnd <= first) return null
  const next = new Tree(paragraph.type, paragraph.children, paragraph.positions, nextEnd - base, paragraph.propValues)
  proseStarts.set(next, first - base)
  const children = tree.children.slice()
  children[children.length - 1] = next
  return new Tree(tree.type, children, tree.positions, tree.length + delta, tree.propValues)
}

function resize(node, from, to, delta, tr, base) {
  const doc = tr.startState.doc
  if (!(node instanceof Tree)) return null
  const name = node.type.name
  if (name === "Paragraph" || name === "CommentBlock" || /^ATXHeading[1-6]$/.test(name)) {
    // Reparse a bounded, self-contained line. Preserve the parent context hash.
    if (node.length > 4096 || doc.lineAt(base).to !== base + node.length) return null
    const text = tr.newDoc.sliceString(base, base + node.length + delta)
    if (text.includes("\n")) return null
    if (name === "Paragraph") {
      // Exclude pipes (GFM table boundary) and leading block-marker syntax.
      if (text.includes("|") || doc.sliceString(base, base + node.length).includes("|")) return null
      if (!/^[\p{L}*_`~$]/u.test(text)) return null
    } else if (name === "CommentBlock") {
      if (!/^\s*<!--/.test(text)) return null
    } else if (!/^#{1,6}(?: |$)/.test(text)) {
      return null
    }
    const local = tr.startState.facet(language).parser.parse(text)
    const block = local.children[0]
    if (local.children.length !== 1 || !(block instanceof Tree) ||
        block.type !== node.type || block.length !== text.length) return null
    return new Tree(node.type, block.children, block.positions, block.length, node.propValues)
  }
  if (!node.type.isAnonymous && !["Document", "BulletList", "OrderedList", "ListItem"].includes(name)) return null
  const index = node.positions.findLastIndex(pos => pos <= from)
  if (index < 0) return null
  const start = node.positions[index]
  if (to > start + node.children[index].length) return null
  const child = resize(node.children[index], from - start, to - start, delta, tr, base + start)
  if (!child) return null
  const children = node.children.slice()
  children[index] = child
  const positions = node.positions.map((pos, i) => i > index ? pos + delta : pos)
  return new Tree(node.type, children, positions, node.length + delta, node.propValues)
}

// Reparse an edited slice of a flat list between two verified item boundaries.
// Keep the original balanced branches outside that slice, including their hashes.
function spliceBlocks(node, start, end, replacement, shift) {
  const children = [], positions = []
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i], pos = node.positions[i]
    if (pos + child.length <= start) {
      children.push(child)
      positions.push(pos)
    } else if (pos >= end) {
      children.push(child)
      positions.push(pos + shift)
    } else if (child.type.isAnonymous && child instanceof Tree) {
      const branch = spliceBlocks(child, start - pos, end - pos, replacement, shift)
      if (branch) {
        children.push(branch.tree)
        positions.push(pos + branch.offset)
      }
    } else if (pos === start) {
      for (let j = 0; j < replacement.children.length; j++) {
        children.push(replacement.children[j])
        positions.push(start + replacement.positions[j])
      }
    }
  }
  if (!children.length) return null
  const offset = positions[0]
  const length = positions.at(-1) + children.at(-1).length - offset
  return {offset, tree:new Tree(node.type, children, positions.map(pos => pos - offset), length, node.propValues)}
}

// Top-level structured blocks (headings, paragraphs, lists, quotes) bounded by
// verified non-merging neighbors can be reparsed locally and spliced into the tree.
function reparseWindow(tree, tr, from, to, delta) {
  if (to > tree.length || to - from > 8192) return {tree: null, reason: "rangeTooLarge"}
  const {doc} = tr.startState
  const isHeading = node => node && /^ATXHeading[1-6]$/.test(node.name)
  const isList = node => node && /^(?:BulletList|OrderedList)$/.test(node.name)
  const reparseable = node => node && /^(?:Paragraph|ATXHeading[1-6]|BulletList|OrderedList|Blockquote)$/.test(node.name)
  const hasBlankGap = (a, b) => a.to <= b.from - 2 && doc.sliceString(a.to, b.from).includes("\n\n")

  let first = tree.topNode.childBefore(from + 1) ?? tree.topNode.firstChild
  if (!first) return {tree: null, reason: "noBlock"}
  if (!reparseable(first)) return {tree: null, reason: "block:" + first.name}

  // Walk left until the predecessor cannot merge with changes inside our window.
  while (first.prevSibling) {
    const prev = first.prevSibling
    if (from >= first.from) {
      if (isHeading(prev)) break
      if (hasBlankGap(prev, first) && !isList(prev) && reparseable(prev)) break
    }
    if (!reparseable(prev) || to - prev.from > 16384) {
      return {tree: null, reason: "leftBoundary:" + prev.name}
    }
    first = prev
  }
  const leading = !first.prevSibling && from <= first.from
  const start = first.from
  const origin = leading ? 0 : start
  if (!leading && from < origin) return {tree: null, reason: "beforeOrigin"}

  let last = first
  while (last.to <= to && last.nextSibling) {
    last = last.nextSibling
    if (!reparseable(last)) return {tree: null, reason: "span:" + last.name}
  }

  // Walk right until we reach a verified guard block that cannot merge with `last`.
  let guard = last.nextSibling
  while (guard) {
    if (!reparseable(guard)) return {tree: null, reason: "guard:" + guard.name}
    if (isHeading(guard)) break
    const next = guard.nextSibling
    const cleanAfter = !next || isHeading(next) || (reparseable(next) && !isList(next) && hasBlankGap(guard, next))
    if (hasBlankGap(last, guard) && !isList(guard) && cleanAfter) break
    if (guard.to - origin > 16384) return {tree: null, reason: "windowTooLarge"}
    last = guard
    guard = guard.nextSibling
  }

  const next = guard?.nextSibling
  const end = next?.from ?? tree.length
  if (end - origin > 32768 || end + delta <= origin || (!next && end !== doc.length)) {
    return {tree: null, reason: "endLimit"}
  }
  const oldText = doc.sliceString(origin, end)
  const text = tr.newDoc.sliceString(origin, end + delta)
  if (/^ {0,3}\[[^\]]+\]:/m.test(oldText) || /^ {0,3}\[[^\]]+\]:/m.test(text)) {
    return {tree: null, reason: "linkRef"}
  }
  const local = tr.startState.facet(language).parser.parse(text)
  if (guard) {
    const localLast = local.topNode.lastChild
    if (!localLast || localLast.type !== guard.type ||
        localLast.from !== guard.from + delta - origin ||
        localLast.to !== guard.to + delta - origin) {
      return {tree: null, reason: "guardMismatch"}
    }
  }
  const replacement = {children: local.children, positions: local.positions.map(pos => pos + origin - start)}
  const result = spliceBlocks(tree, start, end, replacement, delta)
  if (!result) return {tree: null, reason: "spliceFailed"}
  const {children, positions} = result.tree
  return {
    tree: new Tree(tree.type, children, positions.map(pos => pos + result.offset),
      tree.length + delta, tree.propValues),
    windowLen: end - origin
  }
}

// Editing the first marker can split off a paragraph or join it back.
// Keep a pair of unchanged items before reconnecting the balanced list.
function listLead(tree, tr, to, delta) {
  const {doc} = tr.startState
  if (doc.lines < 5 || tree.children.length > 2) return null
  if (to === 1 && delta === -1 && tree.positions[0] === 1 && doc.line(1).to === 0) {
    return new Tree(tree.type, tree.children, tree.positions.map(pos => pos - 1),
      tree.length - 1, tree.propValues)
  }
  if (to > doc.line(1).to) return null
  const list = tree.children.at(-1)
  if (!(list instanceof Tree) || !["OrderedList", "BulletList"].includes(list.type.name)) return null
  const oldBase = tree.positions.at(-1)
  const end = doc.line(4).from
  if (oldBase > doc.line(2).from || end > 4096 || end >= tree.length) return null
  const firstItems = tr.newDoc.sliceString(0, end + delta)
  if (firstItems.split("\n").length !== 4 || /[`~<>\\|]/.test(firstItems)) return null
  const local = tr.startState.facet(language).parser.parse(firstItems)
  const replacement = local.children.at(-1)
  if (!(replacement instanceof Tree) || replacement.type !== list.type ||
      replacement.children.length < 2 || replacement.children.some(item => item.type.name !== "ListItem")) return null
  const base = local.positions.at(-1)
  for (let i = 2; i <= 4; i++) {
    const start = doc.line(i).from
    let node = tree.resolve(start, 1)
    while (node && node.name !== "ListItem") node = node.parent
    if (!node || node.from !== start || node.parent?.from !== oldBase) return null
    if (i < 4 && !replacement.positions.includes(start + delta - base)) return null
  }
  const result = spliceBlocks(list, 0, end - oldBase, replacement, delta + oldBase - base)
  if (!result || result.offset) return null
  const children = local.children.slice()
  children[children.length - 1] = result.tree
  return new Tree(tree.type, children, local.positions, tree.length + delta, tree.propValues)
}

function listEdit(tree, tr, from, to, delta) {
  const {doc} = tr.startState
  if (tree.children.length !== 1 || tree.positions[0] !== 0) return null
  const list = tree.children[0]
  if (!(list instanceof Tree) || !["BulletList", "OrderedList"].includes(list.type.name)) return null
  const first = doc.lineAt(from).number
  const last = doc.lineAt(to).number
  if (first < 2 || last - first > 256) return null
  const start = doc.line(first - 1).from
  const end = last + 1 < doc.lines ? doc.line(last + 2).from : doc.length
  if (end >= tree.length && tree.length < doc.length) return null
  if (end - start > 32768 || end + delta <= start) return null
  const marker = doc.sliceString(0, 1)
  const itemAt = pos => {
    let node = tree.resolve(pos, 1)
    while (node && node.name !== "ListItem") node = node.parent
    return node?.from === pos && node.parent?.name === list.type.name && node.parent.from === 0
  }
  if (!itemAt(start) || (end < doc.length && !itemAt(end))) return null
  const source = tr.newDoc.sliceString(start, end + delta)
  // A merge may leave continuation text. Keep both outer item boundaries intact.
  const lines = source.trimEnd().split("\n")
  if (!lines.every((line, index) => {
    if (/[`~<>\\|]/.test(line)) return false
    if (list.type.name === "OrderedList") {
      if (/^\d{1,9}[.)]( |$)/.test(line)) return true
    } else if (line[0] === marker && (line.length === 1 || line[1] === " ")) return true
    return index > 0 && /^[\p{L}\p{N}]/u.test(line)
  })) return null
  const local = tr.startState.facet(language).parser.parse(source)
  const next = local.children[0]
  if (local.children.length !== 1 || !(next instanceof Tree) || next.type !== list.type ||
      local.positions[0] !== 0 ||
      next.children.some(child => child.type.name !== "ListItem")) return null
  if (end < doc.length && !source.endsWith("\n")) return null
  const result = spliceBlocks(list, start, end, next, delta)
  return result && new Tree(tree.type, [result.tree], [0], tree.length + delta, tree.propValues)
}

export function prepareOrdinaryReuse(tr) {
  if (!tr.docChanged || replacements.has(tr.newDoc)) return
  const started = typeof performance !== "undefined" ? performance.now() : 0
  const state = tr.startState, doc = state.doc
  if (doc.length < 4096) {
    lastReuseInfo = {hit: false, branch: "small", reason: "doc<4096", ms: 0, windowLen: 0}
    return
  }
  const tree = syntaxTree(state)
  if (!tree.length) {
    lastReuseInfo = {hit: false, branch: "none", reason: "emptyTree", ms: 0, windowLen: 0}
    return
  }
  let canResize = false, listChange, count = 0
  let minFrom = Infinity, maxTo = -1
  if (plainDocuments.has(tree)) {
    let replacement
    tr.changes.iterChanges((from, to, a, b, inserted) => {
      count++
      if (inserted.length <= 4096) replacement = changePlainTree(tree, doc, from, to, inserted.toString())
    })
    if (count === 1 && replacement) {
      replacements.set(tr.newDoc, replacement)
      lastReuseInfo = {hit: true, branch: "plain", reason: "ok", ms: (typeof performance !== "undefined" ? performance.now() : 0) - started, windowLen: 0}
    }
    return
  }
  tr.changes.iterChanges((from, to, a, b, inserted) => {
    count++
    if (from < minFrom) minFrom = from
    if (to > maxTo) maxTo = to
    const text = inserted.toString()
    if (text.length <= 256) listChange = {from, to, delta: b - a - (to - from), inserted: text}
    if (to - from > 256 || text.length > 256) return
    if (text.includes("\n") || doc.sliceString(from, to).includes("\n")) return
    canResize = true
  })
  const elapsed = () => Math.round(((typeof performance !== "undefined" ? performance.now() : 0) - started) * 100) / 100
  if (count === 1 && listChange) {
    const {from, to, delta} = listChange
    const hit = (branch, next, windowLen = 0) => {
      if (!next) return false
      replacements.set(tr.newDoc, next)
      lastReuseInfo = {hit: true, branch, reason: "ok", ms: elapsed(), windowLen}
      return true
    }
    if (hit("proseTail", proseTail(tree, tr, from, to, listChange.inserted))) return
    if (canResize && hit("resize", resize(tree, from, to, delta, tr, 0))) return
    if (hit("listLead", listLead(tree, tr, to, delta))) return
    if (hit("listEdit", listEdit(tree, tr, from, to, delta))) return
    const win = reparseWindow(tree, tr, from, to, delta)
    if (hit("reparseWindow", win.tree, win.windowLen ?? 0)) return
    lastReuseInfo = {hit: false, branch: "none", reason: win.reason ?? "miss", ms: elapsed(), windowLen: 0}
    return
  }
  if (count > 1 && minFrom <= maxTo && maxTo - minFrom <= 8192) {
    const totalDelta = tr.newDoc.length - doc.length
    if (Math.abs(totalDelta) <= 4096) {
      const win = reparseWindow(tree, tr, minFrom, maxTo, totalDelta)
      if (win.tree) {
        replacements.set(tr.newDoc, win.tree)
        lastReuseInfo = {hit: true, branch: "reparseWindowMulti", reason: "ok", ms: elapsed(), windowLen: win.windowLen ?? 0}
        return
      }
      lastReuseInfo = {hit: false, branch: "none", reason: "multi:" + (win.reason ?? "miss"), ms: elapsed(), windowLen: 0}
      return
    }
  }
  lastReuseInfo = {hit: false, branch: "none", reason: "changes:" + count, ms: elapsed(), windowLen: 0}
}

export const trackOrdinaryEdit = EditorState.transactionExtender.of(tr => {
  prepareOrdinaryReuse(tr)
  return null
})

export const ordinaryReuse = {
  wrap(parse, input, fragments, ranges) {
    let tree = replacements.get(input.doc)
    if (!tree && input.doc && input.length >= 4096 && !fragments.length) {
      const context = ParseContext.get()
      if (context?.state.doc === input.doc) {
        const parser = context.state.facet(language).parser
        tree = plainDocument(input.doc, parser.parse("文"))
      }
    }
    if (!tree || ranges.length !== 1 || ranges[0].from !== 0 || ranges[0].to !== input.length) return parse
    return {
      get parsedPos() { return parse.parsedPos },
      get stoppedAt() { return parse.stoppedAt },
      stopAt(pos) { parse.stopAt(pos) },
      advance() {
        // A partial tree can satisfy only a request within its known prefix.
        return tree.length >= (parse.stoppedAt ?? input.length) ? tree : parse.advance()
      }
    }
  }
}
