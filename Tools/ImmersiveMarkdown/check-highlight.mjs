import assert from "node:assert/strict"
import {readFile} from "node:fs/promises"
import {seekVisibleChildren} from "./highlight-source.mjs"

const source = await readFile(new URL(import.meta.resolve("@lezer/highlight")), "utf8")
const common = import.meta.resolve("@lezer/common")
const patched = seekVisibleChildren(source).replace("'@lezer/common'", "'" + common + "'")
const {highlightTree, classHighlighter, styleTags, tags} =
  await import("data:text/javascript;base64," + Buffer.from(patched).toString("base64"))
const {parser} = await import("@lezer/markdown")
const styled = parser.configure({props:[styleTags({
  "ATXHeading1/...":tags.heading1, "StrongEmphasis/...":tags.strong,
  ListMark:tags.list, "EmphasisMark":tags.punctuation, "InlineCode":tags.monospace
})]})
let count = 0
for (const text of ["1. **重点** 内容\n".repeat(5000), "# 标题\n\n- **甲**\n  - `代码`\n\n".repeat(1000)]) {
  const tree = styled.parse(text)
  const highlights = (from, to) => {
    const spans = []
    highlightTree(tree, classHighlighter, (a,b,style) => spans.push([a,b,style]), from, to)
    return spans
  }
  const all = highlights(0, text.length)
  assert(all.length > 1000)
  for (let start = 0; start < text.length; start += 137) {
    const end = Math.min(start + 500, text.length)
    const expected = all.filter(([a,b]) => b > start && a < end)
      .map(([a,b,style]) => [Math.max(a,start), Math.min(b,end), style])
    assert.deepEqual(highlights(start,end), expected)
    count++
  }
}
console.log(count, "visible ranges matched whole-document highlighting")
