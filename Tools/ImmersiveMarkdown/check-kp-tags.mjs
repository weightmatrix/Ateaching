import assert from "node:assert/strict"
import {EditorSelection, EditorState} from "@codemirror/state"
import {ensureSyntaxTree, language} from "@codemirror/language"
import {markdown} from "@codemirror/lang-markdown"
import {GFM} from "@lezer/markdown"
import {
  classroomBackspace,
  classroomEnter,
  classroomMarker,
  protectClassroomHierarchy
} from "./hierarchy.js"
import {
  parseKPTag,
  protectKnowledgePoints,
  setKnowledgePointLevel,
  stripKPTags,
  visualLineEnd
} from "./kp-tags.js"
import {lastOrdinaryReuseInfo, ordinaryReuse, trackOrdinaryEdit} from "./ordinary-incremental.js"

function makeView(doc, extra = []) {
  const view = {
    composing: false,
    state: EditorState.create({
      doc,
      extensions: [
        EditorState.lineSeparator.of("\n"),
        protectKnowledgePoints(),
        protectClassroomHierarchy(() => false, () => {}),
        trackOrdinaryEdit,
        markdown({extensions: [GFM, {remove: ["IndentedCode"]}, ordinaryReuse]}),
        ...extra
      ]
    }),
    dispatch(spec) {
      view.state = view.state.update(spec).state
    }
  }
  return view
}

// 1. Tagging across H1..H6, 正文 1..5, 引用 (> ) + UUID preservation on level change + toggle off
{
  const lines = [
    "# 一级", "## 二级", "### 质点", "#### 定义", "##### 大小", "###### 条件",
    "- 正文1", "  - 正文2", "    - 正文3", "      - 正文4", "        - 正文5", "> 引用"
  ]
  const v = makeView(lines.join("\n"))
  for (let row = 1; row <= lines.length; row++) {
    const ln = v.state.doc.line(row)
    v.dispatch({selection: EditorSelection.cursor(ln.to)})
    const level = (row - 1) % 5
    assert.equal(setKnowledgePointLevel(v, level), true)
    const after = v.state.doc.line(row).text
    const tag = parseKPTag(after)
    assert.ok(tag, `Row ${row} should have KP tag: ${after}`)
    assert.equal(tag.level, level)
    assert.match(tag.uuid, /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/)

    // Switch level: UUID MUST stay identical
    const nextLevel = (level + 1) % 5
    assert.equal(setKnowledgePointLevel(v, nextLevel), true)
    const switched = parseKPTag(v.state.doc.line(row).text)
    assert.equal(switched.uuid, tag.uuid)
    assert.equal(switched.level, nextLevel)

    // Toggle same level: cleanly removes tag and leading space
    assert.equal(setKnowledgePointLevel(v, nextLevel), true)
    assert.equal(v.state.doc.line(row).text, lines[row - 1])
  }
}

// 2. Multi-line batch tagging generates distinct UUIDs & skips blank / ateaching-h3 / fenced code
{
  const doc = [
    "### 质点",
    "<!-- ateaching-h3: AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE -->",
    "#### 定义",
    "",
    "```swift",
    "let x = 1",
    "```",
    "- 要点"
  ].join("\n")
  const v = makeView(doc)
  v.dispatch({selection: EditorSelection.range(0, v.state.doc.length)})
  assert.equal(setKnowledgePointLevel(v, 3), true)
  const t1 = parseKPTag(v.state.doc.line(1).text)
  const t2 = parseKPTag(v.state.doc.line(2).text)
  const t3 = parseKPTag(v.state.doc.line(3).text)
  const t6 = parseKPTag(v.state.doc.line(6).text)
  const t8 = parseKPTag(v.state.doc.line(8).text)
  assert.ok(t1 && t3 && t8)
  assert.equal(t2, null)
  assert.equal(t6, null)
  assert.equal(new Set([t1.uuid, t3.uuid, t8.uuid]).size, 3)
  assert.equal(v.state.doc.line(2).text, "<!-- ateaching-h3: AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE -->")
}

// 3. Cursor clamping, Enter at visual EOL & mid-line Enter keep KP tag on original line
{
  const id = "11111111-2222-4333-8444-555555555555"
  const v = makeView(`### 质点 <!-- kp:${id}:L1 -->`)
  // Cursor pushed into comment clamps to visual EOL (index 6: after "### 质点")
  v.dispatch({selection: EditorSelection.cursor(v.state.doc.length)})
  assert.equal(v.state.selection.main.head, 6)

  // Enter at visual EOL keeps KP tag on line 1, clean line 2
  assert.equal(classroomEnter(v), true)
  assert.equal(v.state.doc.line(1).text, `### 质点 <!-- kp:${id}:L1 -->`)
  assert.equal(v.state.doc.line(2).text, "### ")

  // Mid-line Enter keeps KP tag on line 1, moves only visible tail to line 2
  const mid = makeView(`- 质点模型 <!-- kp:${id}:L2 -->`)
  mid.dispatch({selection: EditorSelection.cursor(4)}) // "- 质点|模型"
  assert.equal(classroomEnter(mid), true)
  assert.equal(mid.state.doc.line(1).text, `- 质点 <!-- kp:${id}:L2 -->`)
  assert.equal(mid.state.doc.line(2).text, "- 模型")
}

// 4. Forward delete blocked inside KP tag; classroomBackspace preserves single KP tag cleanly
{
  const id1 = "11111111-2222-4333-8444-555555555555"
  const id2 = "22222222-3333-4444-8555-666666666666"
  const v = makeView(`- 第一行 <!-- kp:${id1}:L1 -->`)
  v.dispatch({changes: {from: 5, to: 10, insert: ""}, userEvent: "delete.forward"})
  assert.equal(v.state.doc.toString(), `- 第一行 <!-- kp:${id1}:L1 -->`)

  // Merge: both lines tagged -> keeps line 1 tag only, never double tags
  const mergeBoth = makeView(`- 上行 <!-- kp:${id1}:L1 -->\n- 下行 <!-- kp:${id2}:L3 -->`)
  mergeBoth.dispatch({selection: EditorSelection.cursor(mergeBoth.state.doc.line(2).from + 2)})
  assert.equal(classroomBackspace(mergeBoth, () => false, () => {}), true)
  assert.equal(mergeBoth.state.doc.toString(), `- 上行下行 <!-- kp:${id1}:L1 -->`)

  // Merge: only line 2 tagged -> retains line 2 tag at merged EOL
  const mergeSecond = makeView(`- 上行\n- 下行 <!-- kp:${id2}:L3 -->`)
  mergeSecond.dispatch({selection: EditorSelection.cursor(mergeSecond.state.doc.line(2).from + 2)})
  assert.equal(classroomBackspace(mergeSecond, () => false, () => {}), true)
  assert.equal(mergeSecond.state.doc.toString(), `- 上行下行 <!-- kp:${id2}:L3 -->`)
}

// 5. Coexistence with image {width=600} + paste duplicate UUID auto-resign
{
  const v = makeView("- ![图](a.png){width=600}")
  v.dispatch({selection: EditorSelection.cursor(10)})
  assert.equal(setKnowledgePointLevel(v, 4), true)
  const text = v.state.doc.line(1).text
  const widthIdx = text.indexOf("{width=600}")
  const kpIdx = text.indexOf("<!-- kp:")
  assert.ok(widthIdx > 0 && kpIdx > widthIdx)

  // Duplicate UUID paste re-signs a fresh UUID
  const id = "11111111-2222-4333-8444-555555555555"
  const dup = makeView(`- 原行 <!-- kp:${id}:L2 -->\n- `)
  dup.dispatch({
    changes: {from: dup.state.doc.length, to: dup.state.doc.length, insert: `复制行 <!-- kp:${id}:L2 -->`},
    userEvent: "input.paste"
  })
  const origTag = parseKPTag(dup.state.doc.line(1).text)
  const pastedTag = parseKPTag(dup.state.doc.line(2).text)
  assert.equal(origTag.uuid, id)
  assert.ok(pastedTag && pastedTag.uuid !== id && pastedTag.level === 2)
  assert.equal(stripKPTags(dup.state.doc.line(1).text), "- 原行")
}

// 6. Long-document KP toggle hits incremental reuse and matches fresh Lezer syntax tree
{
  const section = "# 第一章\n## 第一节\n### 词条\n- 内容\n> 引用\n\n"
  const longDoc = section.repeat(260) + "### 末尾质点\n- 末尾要点\n"
  const v = makeView(longDoc)
  const parser = v.state.facet(language).parser
  ensureSyntaxTree(v.state, v.state.doc.length, 2000)
  v.dispatch({})
  const pos = v.state.doc.toString().lastIndexOf("末尾质点")
  v.dispatch({selection: EditorSelection.cursor(pos)})
  assert.equal(setKnowledgePointLevel(v, 1), true)
  const actual = ensureSyntaxTree(v.state, v.state.doc.length, 2000)
  const nodes = t => { const out = []; t.iterate({enter(n) { out.push([n.name, n.from, n.to]) }}); return out }
  assert.deepEqual(nodes(actual), nodes(parser.parse(v.state.doc.toString())))
  assert.equal(lastOrdinaryReuseInfo().hit, true)
}

// 7. Deleting KP heading body to empty keeps prefix/KP boundary disjoint and retyping stays H5
{
  const id = "FB6CD24E-ED2F-46D6-BBBA-FABBCD5A7287"
  const v = makeView(`##### 方 <!-- kp:${id}:L3 -->`)
  v.dispatch({changes: {from: 6, to: 7, insert: ""}, selection: EditorSelection.cursor(6), userEvent: "delete.backward"})
  const line = v.state.doc.line(1)
  const prefix = classroomMarker(v.state, line)
  const tag = parseKPTag(line.text)
  assert.equal(prefix, "##### ")
  assert.equal(tag.from, 6)
  assert.equal(visualLineEnd(line), 6)
  assert.ok(tag.from >= prefix.length)
  v.dispatch({changes: {from: 6, to: 6, insert: "s"}, selection: EditorSelection.cursor(7), userEvent: "input.type"})
  v.dispatch({changes: {from: 7, to: 7, insert: "d"}, selection: EditorSelection.cursor(8), userEvent: "input.type"})
  assert.equal(v.state.doc.line(1).text, `##### sd <!-- kp:${id}:L3 -->`)
}

// 8. KP rows are deletion-protected and empty KP rows block Enter while non-empty H5 KP keeps H5 on Enter
{
  const id = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
  let blockedDeletes = 0
  let blockedEmptyEnters = 0
  const isKPProtected = (state, row) => parseKPTag(state.doc.line(row).text) !== null
  const view = {
    composing: false,
    state: EditorState.create({
      doc: `##### 上一行\n##### 方程 <!-- kp:${id}:L3 -->\n- 下一行`,
      extensions: [
        EditorState.lineSeparator.of("\n"),
        protectKnowledgePoints(),
        protectClassroomHierarchy(isKPProtected, () => { blockedDeletes += 1 }),
        markdown({extensions: [GFM, {remove: ["IndentedCode"]}]})
      ]
    }),
    dispatch(spec) { this.state = this.state.update(spec).state }
  }
  const line2 = view.state.doc.line(2)
  view.dispatch({selection: EditorSelection.cursor(line2.from + 6)})
  assert.equal(classroomBackspace(view, isKPProtected, () => { blockedDeletes += 1 }), true)
  assert.equal(blockedDeletes, 1)
  assert.equal(view.state.doc.lines, 3)

  // Cross-line selection delete covering KP row is blocked
  view.dispatch({selection: EditorSelection.range(view.state.doc.line(1).from + 6, view.state.doc.line(3).to)})
  view.dispatch({changes: {from: view.state.selection.main.from, to: view.state.selection.main.to, insert: ""}, userEvent: "delete.backward"})
  assert.equal(blockedDeletes, 2)
  assert.equal(view.state.doc.lines, 3)

  // Empty KP row blocks Enter
  const l2Now = view.state.doc.line(2)
  view.dispatch({selection: EditorSelection.cursor(l2Now.from + 8)})
  view.dispatch({changes: {from: l2Now.from + 6, to: l2Now.from + 8, insert: ""}, selection: EditorSelection.cursor(l2Now.from + 6), userEvent: "delete.backward"})
  assert.equal(classroomEnter(view, () => false, isKPProtected, () => { blockedEmptyEnters += 1 }), true)
  assert.equal(blockedEmptyEnters, 1)
  assert.equal(view.state.doc.lines, 3)

  // Non-empty H5 KP row continues as H5 (not H4) on Enter
  const l2Empty = view.state.doc.line(2)
  view.dispatch({changes: {from: l2Empty.from + 6, to: l2Empty.from + 6, insert: "新题"}, selection: EditorSelection.cursor(l2Empty.from + 8), userEvent: "input.type"})
  assert.equal(classroomEnter(view, () => false, isKPProtected, () => { blockedEmptyEnters += 1 }), true)
  assert.equal(view.state.doc.lines, 4)
  assert.equal(view.state.doc.line(3).text, "##### ")
}

// 9. IME/DOM insertion after trailing KP comment on an empty-body heading/list/quote preserves mandatory prefix space
{
  const id = "0EEC9768-D250-4029-9BA6-10AC14834A36"
  for (const [prefix, expected] of [
    ["##### ", `##### dd <!-- kp:${id}:L3 -->`],
    ["- ", `- dd <!-- kp:${id}:L3 -->`],
    ["> ", `> dd <!-- kp:${id}:L3 -->`]
  ]) {
    const v = makeView(`${prefix} <!-- kp:${id}:L3 -->`)
    // Simulate WebKit IME inserting after the concealed KP comment at physical EOL
    const eol = v.state.doc.line(1).to
    v.dispatch({changes: {from: eol, to: eol, insert: "d"}, selection: EditorSelection.cursor(eol + 1), userEvent: "input.type.compose.start"})
    assert.equal(v.state.doc.line(1).text, `${prefix}d <!-- kp:${id}:L3 -->`)
    const pos = v.state.selection.main.head
    v.dispatch({changes: {from: pos, to: pos, insert: "d"}, selection: EditorSelection.cursor(pos + 1), userEvent: "input.type"})
    assert.equal(v.state.doc.line(1).text, expected)
  }
}

console.log("PASS: all 0-4 knowledge point protocol, editing protection, and incremental reuse checks passed")
