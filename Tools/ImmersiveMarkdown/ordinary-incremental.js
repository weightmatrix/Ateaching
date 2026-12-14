import {EditorState} from "@codemirror/state"
import {language, ParseContext, syntaxTree} from "@codemirror/language"
import {Tree} from "@lezer/common"

// Only reuse blocks whose content cannot introduce Markdown delimiters.
// All cache keys are immutable CodeMirror documents or Lezer subtrees.
const replacements = new WeakMap()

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

function resize(node, from, to, delta, tr, base) {
  const doc = tr.startState.doc
  if (!(node instanceof Tree)) return null
  const name = node.type.name
  if (name === "Paragraph") {
    // Reparse a bounded, self-contained line. Preserve the parent context hash.
    if (node.length > 4096 || doc.lineAt(base).to !== base + node.length) return null
    const text = tr.newDoc.sliceString(base, base + node.length + delta)
    if (text.includes("\n") || !/^[\p{L}*_`~$]/u.test(text)) return null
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
function spliceItems(node, start, end, list, shift) {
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
      const branch = spliceItems(child, start - pos, end - pos, list, shift)
      if (branch) {
        children.push(branch.tree)
        positions.push(pos + branch.offset)
      }
    } else if (pos === start) {
      for (let j = 0; j < list.children.length; j++) {
        children.push(list.children[j])
        positions.push(start + list.positions[j])
      }
    }
  }
  if (!children.length) return null
  const offset = positions[0]
  const length = positions.at(-1) + children.at(-1).length - offset
  return {offset, tree:new Tree(node.type, children, positions.map(pos => pos - offset), length, node.propValues)}
}

function listEdit(tree, tr, from, to, delta) {
  const {doc} = tr.startState
  if (tree.length !== doc.length || tree.children.length !== 1 || tree.positions[0] !== 0) return null
  const list = tree.children[0]
  if (!(list instanceof Tree) || list.type.name !== "BulletList") return null
  const first = doc.lineAt(from).number
  const last = doc.lineAt(to).number
  if (first < 2 || last - first > 256) return null
  const start = doc.line(first - 1).from
  const end = last + 1 < doc.lines ? doc.line(last + 2).from : doc.length
  if (end - start > 32768 || end + delta <= start) return null
  const marker = doc.sliceString(0, 1)
  const itemAt = pos => {
    let node = tree.resolve(pos, 1)
    while (node && node.name !== "ListItem") node = node.parent
    return node?.from === pos && node.parent?.name === "BulletList" && node.parent.from === 0
  }
  if (!itemAt(start) || (end < doc.length && !itemAt(end))) return null
  const source = tr.newDoc.sliceString(start, end + delta)
  // A merge may leave continuation text. Keep both outer item boundaries intact.
  const lines = source.trimEnd().split("\n")
  if (!lines.every((line, index) => {
    if (/[`~<>\\|]/.test(line)) return false
    if (line[0] === marker && (line.length === 1 || line[1] === " ")) return true
    return index > 0 && /^[\p{L}\p{N}]/u.test(line)
  })) return null
  const local = tr.startState.facet(language).parser.parse(source)
  const next = local.children[0]
  if (local.children.length !== 1 || !(next instanceof Tree) || next.type !== list.type ||
      local.positions[0] !== 0 ||
      next.children.some(child => child.type.name !== "ListItem")) return null
  if (end < doc.length && !source.endsWith("\n")) return null
  const result = spliceItems(list, start, end, next, delta)
  return result && new Tree(tree.type, [result.tree], [0], tree.length + delta, tree.propValues)
}

export const trackOrdinaryEdit = EditorState.transactionExtender.of(tr => {
  if (!tr.docChanged) return null
  const state = tr.startState, doc = state.doc
  if (doc.length < 4096) return null
  const tree = syntaxTree(state)
  if (!tree.length) return null
  let canResize = false, listChange, count = 0
  if (plainDocuments.has(tree)) {
    let replacement
    tr.changes.iterChanges((from, to, a, b, inserted) => {
      count++
      if (inserted.length <= 4096) replacement = changePlainTree(tree, doc, from, to, inserted.toString())
    })
    if (count === 1 && replacement) replacements.set(tr.newDoc, replacement)
    return null
  }
  tr.changes.iterChanges((from, to, a, b, inserted) => {
    count++
    if (inserted.length <= 256) listChange = {from, to, delta: b - a - (to - from)}
    if (to - from > 256 || inserted.length > 256 ||
        (inserted.length && !textRun.test(inserted.toString())) ||
        (to > from && !textRun.test(doc.sliceString(from, to)))) return
    // Keep a word on the edited line, including after deletion.
    if (!textRun.test(doc.sliceString(Math.max(0, from - 1), from)) &&
        !textRun.test(doc.sliceString(to, to + 1))) return
    canResize = true
  })
  if (count === 1 && listChange) {
    const {from, to, delta} = listChange
    const next = (canResize && resize(tree, from, to, delta, tr, 0)) || listEdit(tree, tr, from, to, delta)
    if (next) replacements.set(tr.newDoc, next)
  }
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
