import assert from "node:assert/strict"
import {EditorSelection, EditorState, Transaction} from "@codemirror/state"
import {markdown} from "@codemirror/lang-markdown"
import {GFM} from "@lezer/markdown"
import {
  classroomBackspace,
  classroomEnter,
  hierarchyTab,
  normalizeClassroomParagraphs,
  normalizeTableParagraphs,
  pendingTableOpenerPattern,
  plainParagraphNormalization,
  protectClassroomHierarchy,
  tableBackspace,
  tableEnter,
  usePlainBody
} from "./hierarchy.js"

function makeView(doc, extensions = []) {
  const view = {
    composing: false,
    state: EditorState.create({
      doc,
      extensions: [
        EditorState.lineSeparator.of("\n"),
        markdown({extensions: [GFM, {remove: ["IndentedCode"]}]}),
        ...extensions
      ]
    }),
    dispatch(spec) {
      view.state = view.state.update(spec).state
    }
  }
  return view
}

function makeClassroomView(doc) {
  return makeView(doc, [protectClassroomHierarchy(() => false, () => {})])
}

function makeTableView(doc) {
  const headers = () => {
    const set = new Set()
    for (let i = 1; i <= view.state.doc.lines; i++) {
      const line = view.state.doc.line(i)
      if (line.text.startsWith("## ")) set.add(line.from)
    }
    return set
  }
  const tableFilter = EditorState.transactionFilter.of(tr => {
    if (!tr.docChanged || tr.annotation(Transaction.remote)) return tr
    const skip = tr.isUserEvent("undo") || tr.isUserEvent("redo") ||
      tr.isUserEvent("input.hierarchy") || tr.isUserEvent("input.classroom.normalize") ||
      tr.isUserEvent("delete.classroom.line") || tr.isUserEvent("input.type.compose")
    if (skip) return tr
    const mappedHeaders = new Set()
    for (let i = 1; i <= tr.newDoc.lines; i++) {
      const line = tr.newDoc.line(i)
      if (line.text.startsWith("## ")) mappedHeaders.add(line.from)
    }
    const ranges = []
    tr.changes.iterChangedRanges((_a, _b, from, to) => {
      ranges.push({from: tr.newDoc.lineAt(from).from, to: tr.newDoc.lineAt(to).to})
    })
    const allowPending = tr.isUserEvent("input.type") && !tr.isUserEvent("input.paste") && !tr.isUserEvent("input.drop")
    const changes = plainParagraphNormalization(tr.state, ranges, {
      allowPending,
      pendingPattern: pendingTableOpenerPattern,
      protectedOffsets: mappedHeaders
    })
    if (!changes.length) return tr
    const norm = tr.state.changes(changes)
    return tr.startState.update({
      changes: tr.changes.compose(norm),
      selection: tr.newSelection.map(norm, 1),
      annotations: tr.annotations,
      filter: false
    })
  })
  const view = makeView(doc, [tableFilter])
  view.isProtectedHeader = (state, row) => state.doc.line(row).text.startsWith("## ")
  view.headerOffsets = headers
  return view
}

// 1. Classroom (上课 & 教案) tests
{
  // Cmd+R disabled
  const v = makeClassroomView("- 内容\n# 标题\n> 注释")
  v.dispatch({selection: EditorSelection.cursor(4)})
  assert.equal(usePlainBody(v, true), true)
  assert.equal(v.state.doc.toString(), "- 内容\n# 标题\n> 注释")

  // Typing on empty doc prefixes "- "
  const empty = makeClassroomView("")
  empty.dispatch({changes: {from: 0, to: 0, insert: "a"}, selection: EditorSelection.cursor(1), userEvent: "input.type"})
  assert.equal(empty.state.doc.toString(), "- a")
  assert.equal(empty.state.selection.main.head, 3)

  // IME composition followed by compositionend normalization
  const ime = makeClassroomView("")
  ime.dispatch({changes: {from: 0, to: 0, insert: "物理"}, selection: EditorSelection.cursor(2), userEvent: "input.type.compose"})
  assert.equal(ime.state.doc.toString(), "物理")
  normalizeClassroomParagraphs(ime, false, true)
  assert.equal(ime.state.doc.toString(), "- 物理")

  // Fenced code opener allowed, inline backtick normalized
  const code = makeClassroomView("")
  for (const ch of ["`", "`", "`"]) {
    const pos = code.state.selection.main.head
    code.dispatch({changes: {from: pos, to: pos, insert: ch}, selection: EditorSelection.cursor(pos + 1), userEvent: "input.type"})
  }
  assert.equal(code.state.doc.toString(), "```")

  const inlineCode = makeClassroomView("")
  inlineCode.dispatch({changes: {from: 0, to: 0, insert: "`"}, selection: EditorSelection.cursor(1), userEvent: "input.type"})
  inlineCode.dispatch({changes: {from: 1, to: 1, insert: "x"}, selection: EditorSelection.cursor(2), userEvent: "input.type"})
  assert.equal(inlineCode.state.doc.toString(), "- `x")

  // Inline math on blank line normalized
  const math = makeClassroomView("")
  math.dispatch({changes: {from: 0, to: 0, insert: "$"}, selection: EditorSelection.cursor(1), userEvent: "input.type"})
  math.dispatch({changes: {from: 1, to: 1, insert: "x"}, selection: EditorSelection.cursor(2), userEvent: "input.type"})
  assert.equal(math.state.doc.toString(), "- $x")

  // Enter on empty list item, blank line, multi-line selection, indented plain line
  const ent = makeClassroomView("- ")
  ent.dispatch({selection: EditorSelection.cursor(2)})
  assert.equal(classroomEnter(ent), true)
  assert.equal(ent.state.doc.toString(), "- \n- ")

  const entBlank = makeClassroomView("")
  assert.equal(classroomEnter(entBlank), true)
  assert.equal(entBlank.state.doc.toString(), "\n- ")

  const entMulti = makeClassroomView("- 甲乙\n- 丙丁")
  entMulti.dispatch({selection: EditorSelection.range(3, 8)})
  assert.equal(classroomEnter(entMulti), true)
  assert.equal(entMulti.state.doc.toString(), "- 甲\n- 丁")

  const entIndent = makeClassroomView("  a")
  entIndent.dispatch({selection: EditorSelection.cursor(1)})
  assert.equal(classroomEnter(entIndent), true)
  assert.equal(entIndent.state.doc.toString(), "- \n- a")

  // Backspace: single empty marker stays, blank line above deleted without losing marker, literal block above blocked
  const bsSingle = makeClassroomView("- ")
  bsSingle.dispatch({selection: EditorSelection.cursor(2)})
  assert.equal(classroomBackspace(bsSingle, () => false, () => {}), true)
  assert.equal(bsSingle.state.doc.toString(), "- ")

  const bsBlank = makeClassroomView("\n- hello")
  bsBlank.dispatch({selection: EditorSelection.cursor(3)})
  assert.equal(classroomBackspace(bsBlank, () => false, () => {}), true)
  assert.equal(bsBlank.state.doc.toString(), "- hello")

  const bsJoin = makeClassroomView("- 上行\n  - 甲")
  bsJoin.dispatch({selection: EditorSelection.cursor(9)})
  assert.equal(classroomBackspace(bsJoin, () => false, () => {}), true)
  assert.equal(bsJoin.state.doc.toString(), "- 上行甲")

  // Cmd+Backspace on last line preserves prefix
  const cmdBs = makeClassroomView("- hello")
  cmdBs.dispatch({changes: {from: 0, to: 7, insert: ""}, selection: EditorSelection.cursor(0), userEvent: "delete.backward"})
  assert.equal(cmdBs.state.doc.toString(), "- ")

  // Multi-line paste inherits list indent / quote / default "- "
  const paste1 = makeClassroomView("- 前文")
  paste1.dispatch({changes: {from: 4, to: 4, insert: "第一行\n第二行\n\n第三行"}, selection: EditorSelection.cursor(15), userEvent: "input.paste"})
  assert.equal(paste1.state.doc.toString(), "- 前文第一行\n- 第二行\n\n- 第三行")

  const paste2 = makeClassroomView("  - 二级")
  paste2.dispatch({changes: {from: 6, to: 6, insert: "甲\n乙"}, selection: EditorSelection.cursor(9), userEvent: "input.paste"})
  assert.equal(paste2.state.doc.toString(), "  - 二级甲\n  - 乙")

  const paste3 = makeClassroomView("> 注释")
  paste3.dispatch({changes: {from: 4, to: 4, insert: "甲\n乙"}, selection: EditorSelection.cursor(7), userEvent: "input.paste"})
  assert.equal(paste3.state.doc.toString(), "> 注释甲\n> 乙")

  // Opening existing doc does NOT auto-modify untouched plain lines
  const existing = makeClassroomView("# 标题\n旧普通正文")
  normalizeClassroomParagraphs(existing)
  assert.equal(existing.state.doc.toString(), "# 标题\n旧普通正文")
}

// 2. Single-List Table (单列表格) tests
{
  const t1 = makeTableView("## 课堂内容\n")
  t1.dispatch({changes: {from: 8, to: 8, insert: "a"}, selection: EditorSelection.cursor(9), userEvent: "input.type"})
  assert.equal(t1.state.doc.toString(), "## 课堂内容\n- a")

  // Typing "- 重点" does not double prefix
  const t2 = makeTableView("## 课堂内容\n")
  let pos = 8
  for (const ch of ["-", " ", "重", "点"]) {
    t2.dispatch({changes: {from: pos, to: pos, insert: ch}, selection: EditorSelection.cursor(pos + 1), userEvent: "input.type"})
    pos = t2.state.selection.main.head
  }
  assert.equal(t2.state.doc.toString(), "## 课堂内容\n- 重点")

  // Typing "1. 第一" works; typing "10分" auto-prefixes "- "
  const t3 = makeTableView("## 课堂内容\n")
  pos = 8
  for (const ch of ["1", ".", " ", "第", "一"]) {
    t3.dispatch({changes: {from: pos, to: pos, insert: ch}, selection: EditorSelection.cursor(pos + 1), userEvent: "input.type"})
    pos = t3.state.selection.main.head
  }
  assert.equal(t3.state.doc.toString(), "## 课堂内容\n1. 第一")

  const t4 = makeTableView("## 课堂内容\n")
  pos = 8
  for (const ch of ["1", "0", "分"]) {
    t4.dispatch({changes: {from: pos, to: pos, insert: ch}, selection: EditorSelection.cursor(pos + 1), userEvent: "input.type"})
    pos = t4.state.selection.main.head
  }
  assert.equal(t4.state.doc.toString(), "## 课堂内容\n- 10分")

  // Pending "1" + Enter normalizes to "- 1\n- "
  const t5 = makeTableView("## 课堂内容\n")
  t5.dispatch({changes: {from: 8, to: 8, insert: "1"}, selection: EditorSelection.cursor(9), userEvent: "input.type"})
  assert.equal(tableEnter(t5, t5.isProtectedHeader), true)
  assert.equal(t5.state.doc.toString(), "## 课堂内容\n- 1\n- ")

  // Pending "1" + blur normalizes to "- 1"
  const t6 = makeTableView("## 课堂内容\n")
  t6.dispatch({changes: {from: 8, to: 8, insert: "1"}, selection: EditorSelection.cursor(9), userEvent: "input.type"})
  normalizeTableParagraphs(t6, t6.headerOffsets())
  assert.equal(t6.state.doc.toString(), "## 课堂内容\n- 1")

  // Enter after ### heading produces "- "
  const t7 = makeTableView("## 课堂内容\n### 小节")
  t7.dispatch({selection: EditorSelection.cursor(t7.state.doc.length)})
  assert.equal(tableEnter(t7, t7.isProtectedHeader), true)
  assert.equal(t7.state.doc.toString(), "## 课堂内容\n### 小节\n- ")

  // Backspace at "- |hello" below header is blocked; at empty "- |" clears to ""
  const t8 = makeTableView("## 课堂内容\n- hello")
  t8.dispatch({selection: EditorSelection.cursor(10)})
  assert.equal(tableBackspace(t8, t8.isProtectedHeader), true)
  assert.equal(t8.state.doc.toString(), "## 课堂内容\n- hello")

  const t9 = makeTableView("## 课堂内容\n- ")
  t9.dispatch({selection: EditorSelection.cursor(10)})
  assert.equal(tableBackspace(t9, t9.isProtectedHeader), true)
  assert.equal(t9.state.doc.toString(), "## 课堂内容\n")

  // Multi-line paste on blank cell
  const t10 = makeTableView("## 课堂内容\n")
  t10.dispatch({changes: {from: 8, to: 8, insert: "甲\n乙"}, selection: EditorSelection.cursor(11), userEvent: "input.paste"})
  assert.equal(t10.state.doc.toString(), "## 课堂内容\n- 甲\n- 乙")
}

// 3. Ordinary Markdown (普通MD) still supports plain body
{
  const ord = makeView("- 内容\n# 标题")
  ord.dispatch({selection: EditorSelection.cursor(4)})
  assert.equal(usePlainBody(ord, false), true)
  assert.equal(ord.state.doc.toString(), "内容\n# 标题")
  ord.dispatch({selection: EditorSelection.cursor(6)})
  assert.equal(usePlainBody(ord, false), true)
  assert.equal(ord.state.doc.toString(), "内容\n标题")
}

// 4. Full 12-level Tab / Shift+Tab chain: H1..H6 -> 正文 1..5 -> 引用 (> )
{
  const chain = [
    "# 项", "## 项", "### 项", "#### 项", "##### 项", "###### 项",
    "- 项", "  - 项", "    - 项", "      - 项", "        - 项", "> 项"
  ]
  for (const classroom of [false, true]) {
    const v = classroom ? makeClassroomView("# 项") : makeView("# 项")
    v.dispatch({selection: EditorSelection.cursor(v.state.doc.length)})
    for (let i = 1; i < chain.length; i++) {
      assert.equal(hierarchyTab(false, {classroom})(v), true)
      assert.equal(v.state.doc.toString(), chain[i])
    }
    // Extra Tab at level 12 (> ) stays at level 12
    assert.equal(hierarchyTab(false, {classroom})(v), true)
    assert.equal(v.state.doc.toString(), "> 项")
    // Shift+Tab walks all the way back from 引用 -> 正文 5..1 -> H6..H1
    for (let i = chain.length - 2; i >= 0; i--) {
      assert.equal(hierarchyTab(true, {classroom})(v), true)
      assert.equal(v.state.doc.toString(), chain[i])
    }
  }
  // Numbered list at 正文 5 (8 spaces) + Tab -> 引用 (> ) and renumbers sibling
  const num = makeClassroomView("        1. 甲\n        2. 乙")
  num.dispatch({selection: EditorSelection.cursor(11)})
  assert.equal(hierarchyTab(false, {classroom: true})(num), true)
  assert.equal(num.state.doc.toString(), "> 甲\n        1. 乙")

  // Single-list table clamps Shift+Tab heading at H3 and still reaches 引用 (> )
  const tbl = makeTableView("## 字段\n### 项")
  tbl.dispatch({selection: EditorSelection.cursor(tbl.state.doc.length)})
  assert.equal(hierarchyTab(true, {minHeadingLevel: 3})(tbl), true)
  assert.equal(tbl.state.doc.toString(), "## 字段\n### 项")
  for (let i = 0; i < 9; i++) assert.equal(hierarchyTab(false, {minHeadingLevel: 3})(tbl), true)
  assert.equal(tbl.state.doc.toString(), "## 字段\n> 项")
}

console.log("PASS: all classroom, single-list table, and ordinary Markdown plain-body checks passed")
