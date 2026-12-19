// [暂时] 仅拼接到临时编辑器，在同步事务内累计解析、装饰与整段图片判断。
import {deleteCharBackward, deleteCharForward} from "@codemirror/commands"
import {ParseContext} from "@codemirror/language"

let metrics
function measured(stage, action) {
  if (!metrics) return action()
  const start = performance.now()
  try { return action() }
  finally { metrics[stage] += performance.now() - start }
}

const originalWork = ParseContext.prototype.work
ParseContext.prototype.work = function(...args) {
  return measured("parse", () => originalWork.apply(this, args))
}

function sample(action) {
  metrics = {parse: 0, preview: 0, image: 0}
  const start = performance.now()
  action()
  const result = {...metrics, total: performance.now() - start}
  metrics = null
  return result
}

window.measureMarkdown = async (manual, selected = []) => {
  const line = "中文正文，普通文本与标点。\n"
  const cases = [500, 5000, 20000].flatMap(count => [
    ["连续" + count, line.repeat(count)],
    ["分段" + count, (line.repeat(9) + line.slice(0,-2) + "\n\n").repeat(count / 10)]
  ])
  cases.push(["连续100000", line.repeat(100000)], ["混排", "中文 English words, mixed text.\n".repeat(20000)], ["列表", "- **重点** 中文正文与标点。\n".repeat(5000)],
    ["公式", "计算 $x^2+y^2$ 的值。\n\n".repeat(5000)],
    ["表格", "|甲|乙|\n|---|---|\n|一|二|\n\n".repeat(1000)],
    ["代码", "```js\nconst value = 42\n```\n\n".repeat(1000)],
    ["说明书", manual])
  cases.push(["标题长文", "# 课堂\n\n" + line.repeat(20000)],
    ["粗体长文", "正文 **重点** 与 $x^2$\n" + line.repeat(20000)],
    ["编号", "1. 编号内容\n".repeat(20000)],
    ["章节", "## 小节\n\n正文 **重点** 和 $x$。\n\n".repeat(5000)],
    ["上课混合", Array.from({length: 200}, (_, i) =>
      `## 第${i + 1}节 力学基础\n### 考点${i + 1}\n- 核心公式 $F=ma$ 与 **牛顿第二定律**\n  - 推导步骤与例题说明\n|物理量|单位|\n|---|---|\n|力|N|\n![图${i + 1}](images/p${i + 1}.png){width=240}\n> 课堂提示：注意受力分析。\n\n`
    ).join("")])
  const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
  const rows = ["|样本|UTF16|操作|均值|P95|最大|解析均值|装饰均值|其中图片判断|",
    "|---|---:|---|---:|---:|---:|---:|---:|---:|"]
  let id = 0
  const lessonMode = selected.includes("--lesson")
  const filtered = selected.filter(item => item !== "--lesson")
  const lessonPrefixes = [["第{n}章"], ["{n}."], ["（{n}）"], [""], [""], [""], ["{n}."], ["•"], ["-"], ["•"], ["-"], ["•"], [""]]
  for (const [name, source] of cases) {
    if (filtered.length && !filtered.includes(name)) continue
    const protectedRows = lessonMode
      ? source.split("\n").map((line, i) => line.startsWith("### ") ? i + 1 : 0).filter(Boolean)
      : []
    const report = (operation, samples) => {
      const mean = key => (samples.reduce((sum, item) => sum + item[key], 0) / samples.length).toFixed(2)
      const times = samples.map(item => item.total).sort((a,b) => a-b)
      rows.push([name, source.length, operation, mean("total"), times[Math.ceil(times.length*.95)-1],
        times.at(-1), mean("parse"), mean("preview"), mean("image")].join(" | "))
    }
    const opens = [], openCore = [], openStyle = []
    for (let i = 0; i < 3; i++) {
      let s1, s2 = {total: 0, parse: 0, preview: 0, image: 0}
      s1 = sample(() => {
        window.immersive.open(source, ++id, 0, "", true, false, lessonMode, protectedRows)
      })
      if (lessonMode) {
        s2 = sample(() => {
          window.immersive.style({}, false, false, lessonPrefixes)
        })
      }
      openCore.push(s1)
      if (lessonMode) openStyle.push(s2)
      opens.push({
        total: s1.total + s2.total,
        parse: s1.parse + s2.parse,
        preview: s1.preview + s2.preview,
        image: s1.image + s2.image
      })
      await frame()
      await frame()
    }
    report("打开", opens)
    if (lessonMode) {
      report("打开:open", openCore)
      report("打开:style", openStyle)
    }
    send({kind:"resetProbe", source})
    for (const [label, ratio] of [["首",0], ["中",.5], ["尾",1]]) {
      const target = editor.state.doc.lineAt(Math.floor(source.trimEnd().length * ratio))
      const pos = ratio === 1 ? target.to : target.from + (name === "列表" ? 4 : 0)
      window.immersive.reveal(pos, -1, -1)
      await frame()
      await frame()
      await frame()
      const insert = [], remove = []
      for (let i = 0; i < 20; i++) {
        insert.push(sample(() => editor.dispatch({changes:{from:pos, insert:"字"},
          selection:{anchor:pos+1}, userEvent:"input.type"})))
        await frame()
        remove.push(sample(() => editor.dispatch({changes:{from:pos, to:pos+1},
          selection:{anchor:pos}, userEvent:"delete.backward"})))
        await frame()
      }
      report(label+"输入", insert)
      report(label+"删除", remove)
    }
    if (name.startsWith("连续") || ["列表", "混排", "说明书", "标题长文", "粗体长文", "编号", "章节"].includes(name)) {
      for (const [label, command, position] of [
        ["连续退格", deleteCharBackward, source.trimEnd().length],
        ["向前删除", deleteCharForward, 0],
        ["选区删除", deleteCharBackward, Math.floor(source.length / 2)]
      ]) {
        const samples = []
        const selection = label === "选区删除"
          ? {anchor:position, head:position + 1000} : {anchor:position}
        editor.dispatch({selection, scrollIntoView:true})
        await frame()
        await frame()
        const repeats = label === "选区删除" ? 1 : 60
        for (let i = 0; i < repeats; i++) {
          samples.push(sample(() => command(editor)))
          await frame()
        }
        report(label, samples)
        let undos = 0
        while (editor.state.doc.length < source.length && undos++ < repeats) undo(editor)
        if (editor.state.doc.toString() !== source) throw Error(name + label + "撤销失败")
        await frame()
      }
    }
    const jumps = []
    for (let i = 1; i <= 20; i++) {
      jumps.push(sample(() => window.immersive.reveal(Math.floor(source.length*i/20), -1, -1)))
      await frame()
      await frame()
    }
    report("跳转", jumps)
    if (lessonMode && ["上课混合", "章节", "说明书"].includes(name)) {
      const enterSamples = [], mergeSamples = []
      const midLine = editor.state.doc.lineAt(Math.floor(source.trimEnd().length * 0.5))
      const pos = Math.min(midLine.to, midLine.from + Math.max(2, Math.floor((midLine.to - midLine.from) / 2)))
      window.immersive.reveal(pos, -1, -1)
      await frame()
      await frame()
      for (let i = 0; i < 20; i++) {
        enterSamples.push(sample(() => editor.dispatch({
          changes: {from: pos, insert: "\n"},
          selection: {anchor: pos + 1},
          userEvent: "input"
        })))
        await frame()
        mergeSamples.push(sample(() => editor.dispatch({
          changes: {from: pos, to: pos + 1},
          selection: {anchor: pos},
          userEvent: "delete.backward"
        })))
        await frame()
      }
      report("回车换行", enterSamples)
      report("退格合并", mergeSamples)
    }
    if (lessonMode && ["上课混合", "章节"].includes(name)) {
      const mosaicOpen = [sample(() => {
        window.immersive.style({"--lecture-presentation": "mosaic"}, false, false, lessonPrefixes)
      })]
      await frame()
      await frame()
      report("错落:切入", mosaicOpen)
      const mosaicInsert = [], mosaicDelete = [], mosaicNav = []
      const midOffset = Math.floor(source.trimEnd().length * 0.5)
      const midLine = editor.state.doc.lineAt(midOffset)
      const editPos = Math.min(midLine.to, midLine.from + Math.max(4, Math.floor((midLine.to - midLine.from) / 2)))
      window.immersive.reveal(editPos, -1, -1)
      await frame()
      await frame()
      for (let i = 0; i < 20; i++) {
        mosaicInsert.push(sample(() => editor.dispatch({
          changes: {from: editPos, insert: "字"},
          selection: {anchor: editPos + 1},
          userEvent: "input.type"
        })))
        await frame()
        mosaicDelete.push(sample(() => editor.dispatch({
          changes: {from: editPos, to: editPos + 1},
          selection: {anchor: editPos},
          userEvent: "delete.backward"
        })))
        await frame()
      }
      report("错落:输入", mosaicInsert)
      report("错落:删除", mosaicDelete)
      if (editor.state.doc.toString() !== source) throw Error(name + "错落编辑一致性校验失败")
      for (let i = 0; i < 20; i++) {
        mosaicNav.push(sample(() => structuredLecture.navigate(i % 2 === 0 ? 1 : -1)))
        await frame()
      }
      report("错落:切节", mosaicNav)
      window.immersive.style({}, false, false, lessonPrefixes)
      await frame()
    }
    send({kind:"checkProbe", source})
  }
  return rows.join("\n")
}
