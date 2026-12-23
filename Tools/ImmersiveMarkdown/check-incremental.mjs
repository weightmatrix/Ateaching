import assert from "node:assert/strict"
import {EditorState} from "@codemirror/state"
import {ensureSyntaxTree, language} from "@codemirror/language"
import {markdown} from "@codemirror/lang-markdown"
import {GFM} from "@lezer/markdown"
import {lastOrdinaryReuseInfo, ordinaryReuse, trackOrdinaryEdit} from "./ordinary-incremental.js"
import {hierarchyTab} from "./hierarchy.js"

function ranges(tree) {
  const nodes = []
  tree.iterate({enter(node) { nodes.push([node.name, node.from, node.to]) }})
  return nodes
}

let checked = 0
const samples = ["中文 English words, mixed text.\n", "普通中文正文。\n", "- **重点** 普通文字\n", "1. 英文 English\n",
  "## 标题\n\n正文\n\n", "- 一级\n  - 二级\n", "正文 ![甲](a.png)\n\n", "正文 $a$ **粗体**\n\n"]
const documents = samples.map(sample => sample.repeat(Math.ceil(4300/sample.length)))
documents.push("# 课堂\n\n" + "普通中文正文。\n".repeat(1000),
  "正文 **重点**\n" + "普通中文正文。\n".repeat(1000),
  "## 标题\n\n正文 **粗体**\n\n".repeat(600),
  Array.from({length:800}, (_, i) => (i+1) + ". 文字内容\n").join(""),
  "###### $E_k = hv - W_0 $；\n- $E_k$是打出电子的初动能；\n# 1.12.电磁感应\n# 1.12.电磁感应章\n".repeat(80),
  "甲 乙\n|---|---|\n一 二\n\n".repeat(260))
for (const doc of documents) {
  let state = EditorState.create({doc,
    extensions:[trackOrdinaryEdit, markdown({extensions:[GFM, ordinaryReuse]})]})
  const parser = state.facet(language).parser
  ensureSyntaxTree(state, state.doc.length, 1000)
  state = state.update({}).state
  const apply = changes => {
    state = state.update({changes}).state
    const actual = ensureSyntaxTree(state, state.doc.length, 1000)
    assert.deepEqual(ranges(actual), ranges(parser.parse(state.doc.toString())))
    checked++
  }
  for (let i = 0; i < 40; i++) apply({from:0, to:1})
  apply({from:0, insert:doc.slice(0,40)})
  for (const ratio of [0, .5, 1]) {
    const from = Math.floor((state.doc.length-1)*ratio)
    for (const insert of ["字", "🙂", "\n", "**", "# ", "a", "\n\n", "\\", "/", "+", "-", ",", ".", ")", "|", " "]) {
      apply({from, insert})
      apply({from, to:from+insert.length})
    }
  }
  for (let i = 0; i < 65; i++) apply({from:state.doc.length-2, to:state.doc.length-1})
  let seed = 42
  const random = max => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0
    return seed % max
  }
  for (let i = 0; i < 60; i++) {
    const from = random(state.doc.length - 30)
    const insert = ["", "a", "字", " ", "**", "\n"][random(6)]
    apply({from, to:from + random(10), insert})
  }
  apply([{from:1, insert:"甲"}, {from:100, insert:"乙"}])
  apply({from:100, to:1200})
}

// Verify Tab / Shift+Tab across all 12 hierarchy levels on a long lesson-plan-like document
// both hits incremental reuse and matches a fresh full syntax tree.
{
  const section = "# 第一章 力学\n## 第一节 牛顿定律\n### 例题一\n- 第一条要点\n  - 二级说明\n> 引用提示\n\n"
  const longDoc = section.repeat(300) + "## 末尾小节\n###### 演示标题\n- 末尾要点\n"
  let state = EditorState.create({
    doc: longDoc,
    extensions: [trackOrdinaryEdit, markdown({extensions: [GFM, {remove: ["IndentedCode"]}, ordinaryReuse]})]
  })
  const parser = state.facet(language).parser
  ensureSyntaxTree(state, state.doc.length, 2000)
  state = state.update({}).state
  const view = {
    composing: false,
    get state() { return state },
    dispatch(spec) {
      state = state.update(spec).state
      const actual = ensureSyntaxTree(state, state.doc.length, 2000)
      assert.deepEqual(ranges(actual), ranges(parser.parse(state.doc.toString())))
      const info = lastOrdinaryReuseInfo()
      assert.equal(info.hit, true, "Expected incremental reuse hit on Tab/Shift+Tab: " + JSON.stringify(info))
      checked++
    }
  }
  const targetOffset = state.doc.toString().lastIndexOf("演示标题")
  state = state.update({selection: {anchor: targetOffset}}).state
  for (let i = 0; i < 6; i++) hierarchyTab(false, {classroom: true})(view) // H6 -> 正文1..5 -> 引用 (> )
  for (let i = 0; i < 11; i++) hierarchyTab(true, {classroom: true})(view) // 引用 -> 正文5..1 -> H6..H1
  for (let i = 0; i < 5; i++) hierarchyTab(false, {classroom: true})(view) // H1 -> H6
}
console.log(checked, "edits matched fresh syntax trees")
