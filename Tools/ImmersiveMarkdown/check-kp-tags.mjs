import assert from "node:assert/strict"
import {EditorSelection, EditorState} from "@codemirror/state"
import {ensureSyntaxTree, language} from "@codemirror/language"
import {markdown} from "@codemirror/lang-markdown"
import {GFM} from "@lezer/markdown"
import {
  classroomBackspace,
  classroomEnter,
  protectClassroomHierarchy
} from "./hierarchy.js"
import {
  parseKPTag,
  protectKnowledgePoints,
  setKnowledgePointLevel,
  stripKPTags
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

console.log("PASS: all 0-4 knowledge point protocol, editing protection, and incremental reuse checks passed")
