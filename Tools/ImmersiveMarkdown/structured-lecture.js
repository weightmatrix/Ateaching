import {GFM, parser} from "@lezer/markdown"
import marked from "../../ATeaching/MarkdownAssets/marked.min.js"

const lectureParser = parser.configure(GFM)
const headingDepth = /^(?:ATX|Setext)Heading([1-6])$/
const editableLayouts = new WeakMap()

function editableBlocks(tree) {
  if (editableLayouts.has(tree)) return editableLayouts.get(tree)
  const blocks = []
  let inTopic = false, keyword = 0
  for (let node = tree.topNode.firstChild; node; node = node.nextSibling) {
    const level = Number(headingDepth.exec(node.name)?.[1] ?? 0)
    if (level && level <= 3) inTopic = level === 3
    if (!inTopic) continue
    if (level === 3 || level === 4) keyword = 0
    if (level === 5) keyword++
    const lane = keyword % 2 ? " md-lecture-start" : " md-lecture-inset"
    let kind
    if (level === 3) kind = "md-lecture-topic-title"
    else if (level === 4) kind = "md-lecture-category"
    else if (level === 5) kind = "md-lecture-keyword" + lane
    else if (level === 6) kind = "md-lecture-main-text" + lane
    else if (node.name === "BulletList" || node.name === "OrderedList") kind = "md-lecture-note" + lane
    if (!kind) continue
    const previous = blocks.at(-1)
    if (level === 6 && previous?.kind === kind && previous.to + 1 === node.from) {
      previous.to = node.to
    } else {
      blocks.push({from: node.from, to: node.to, kind})
    }
  }
  editableLayouts.set(tree, blocks)
  return blocks
}

// Use line decorations so the editable layout and the source share one
// CodeMirror document, selection, viewport and undo history.
export function decorateEditableLecture(tree, doc, visibleRanges, lineClass) {
  const blocks = editableBlocks(tree)
  for (const visible of visibleRanges) {
    const first = doc.lineAt(visible.from), last = doc.lineAt(visible.to)
    let low = 0, high = blocks.length
    while (low < high) {
      const middle = (low + high) >>> 1
      if (blocks[middle].to < first.from) low = middle + 1
      else high = middle
    }
    for (let index = low; index < blocks.length && blocks[index].from <= last.to; index++) {
      const block = blocks[index]
      const start = doc.lineAt(block.from).number
      const end = doc.lineAt(Math.max(block.from, block.to - 1)).number
      for (let row = Math.max(start, first.number); row <= Math.min(end, last.number); row++) {
        const edges = (row === start ? " md-lecture-block-first" : "") + (row === end ? " md-lecture-block-last" : "")
        lineClass(doc.line(row).from, block.kind + edges)
      }
    }
  }
}

function element(tag, text, className) {
  const node = document.createElement(tag)
  if (text) node.textContent = text
  if (className) node.className = className
  return node
}

function makeTopics(doc) {
  const source = doc.toString()
  const tree = lectureParser.parse(source)
  const topics = []
  let section = "", topic, group, card, keyword = "", pending = 0

  function addTopic(title, from) {
    topic = {title, section, from, groups: []}
    topics.push(topic)
    group = card = undefined
    keyword = ""
  }
  function addGroup(title = "") {
    group = {title, cards: []}
    topic.groups.push(group)
    card = undefined
  }
  function addCard(title, body = "") {
    if (!group) addGroup()
    card = {title, body, extra: ""}
    group.cards.push(card)
  }
  function appendProse(to) {
    const body = source.slice(pending, to)
      .replace(/^\s*<!--[ \t]*(?:ateaching-h3:[^\r\n]*|ateaching:plain)[ \t]*-->[ \t]*$/gm, "").trim()
    if (!body) return
    if (!topic) addTopic(section || "正文", pending)
    if (!card) addCard(keyword)
    card.extra += (card.extra ? "\n\n" : "") + body
  }

  for (let node = tree.topNode.firstChild; node; node = node.nextSibling) {
    const level = Number(headingDepth.exec(node.name)?.[1])
    if (!level) continue
    const title = source.slice(node.from, doc.lineAt(node.from).to)
      .replace(/^ {0,3}#{1,6}(?:[ \t]+|$)/, "").replace(/[ \t]+#+[ \t]*$/, "").trim()
    appendProse(node.from)
    if (level <= 5 && keyword && !card) addCard(keyword)
    pending = node.to
    if (level <= 2) {
      section = title
      topic = group = card = undefined
      keyword = ""
    } else if (level === 3) {
      addTopic(title || "未命名词条", node.from)
    } else {
      if (!topic) addTopic(section || "正文", node.from)
      if (level === 4) {
        addGroup(title)
        keyword = ""
      } else if (level === 5) {
        keyword = title
        card = undefined
      } else {
        addCard(keyword, title)
      }
    }
  }
  appendProse(source.length)
  if (keyword && !card) addCard(keyword)
  return topics
}

export function createStructuredLecture({katex, edit, moved, openLink}) {
  let panel, returnButton, editor, mode, doc, topics, index = 0
  let reading = false
  const content = window.markdownContent

  function rich(target, source, inline = false) {
    if (!source) return
    window.marked = marked
    const html = content.parse(source, inline, true)
    target.append(content.fragment(html, {
      imageURL: value => {
        let path = value
        try { path = decodeURIComponent(value) } catch { /* Preserve an unescaped percent sign. */ }
        return "ateaching-md-image://relative/?path=" + encodeURIComponent(path)
      }
    }))
    content.renderMathText(target, katex)
  }

  function loadTopics(offset) {
    if (editor.state.doc !== doc) {
      doc = editor.state.doc
      topics = makeTopics(doc)
    }
    index = Math.max(0, topics.findLastIndex(topic => topic.from <= offset))
  }

  function hide() {
    if (!editor) return
    panel.hidden = true
    editor.dom.inert = false
    editor.dom.removeAttribute("aria-hidden")
    editor.dom.classList.remove("md-structure-source-hidden")
    reading = false
  }

  function renderCard(card) {
    const box = element("article", "", "md-structure-card")
    const compact = !card.extra && card.body.length <= 32
    const source = card.body + "\n" + card.extra
    const long = source.length > 115 ||
      /(^|\n)[ \t]*(?:[#>]|\|.*\||~~~|```)|!\[|<img\b/.test(source)
    if (long) box.classList.add("md-structure-wide")
    else if (compact && mode === "mosaic") box.classList.add("md-structure-small")
    if (card.title) rich(box.appendChild(element("h3","")), card.title, true)
    if (card.body) rich(box.appendChild(element("div", "", "md-structure-content")), card.body, true)
    if (card.extra) rich(box.appendChild(element("div", "", "md-structure-extra")), card.extra)
    return box
  }

  function show(offset, focus = false) {
    if (!mode || !editor) return false
    loadTopics(offset)
    if (!topics.length) { hide(); return false }
    const topic = topics[index]
    const guide = element("nav", "", "md-structure-guide")
    guide.setAttribute("aria-label", "词条导航")
    const select = element("select", "")
    select.setAttribute("aria-label", "选择词条")
    for (const [i, entry] of topics.entries()) {
      const option = element("option", entry.title)
      option.value = i
      select.append(option)
    }
    select.value = index
    select.onchange = () => show(topics[Number(select.value)].from, true)
    const button = (label, action) => {
      const node = element("button", label)
      node.type = "button"
      node.onclick = action
      return node
    }
    const previous = button("上一词条", () => show(topics[index - 1].from, true))
    previous.disabled = index === 0
    const next = button("下一词条", () => show(topics[index + 1].from, true))
    next.disabled = index === topics.length - 1
    guide.append(select, previous, next, button("编辑词条", () => {
      hide()
      returnButton.hidden = false
      edit(topic.from, true)
    }))
    const page = element("article", "", "md-structure-page")
    const hero = element("header", "", "md-structure-hero")
    if (topic.section && topic.section !== topic.title) hero.append(element("p", topic.section))
    const heading = element("h1", "")
    heading.tabIndex = -1
    rich(heading, topic.title, true)
    hero.append(heading)
    page.append(hero)
    for (const group of topic.groups) {
      const section = element("section", "", "md-structure-group")
      if (group.title) rich(section.appendChild(element("h2", "")), group.title, true)
      const grid = element("div", "", "md-structure-grid")
      for (const card of group.cards) grid.append(renderCard(card))
      section.append(grid)
      page.append(section)
    }
    panel.dataset.presentation = mode
    panel.replaceChildren(guide, page)
    editor.contentDOM.blur()
    editor.dom.inert = true
    editor.dom.setAttribute("aria-hidden", "true")
    editor.dom.classList.add("md-structure-source-hidden")
    returnButton.hidden = true
    panel.hidden = false
    panel.scrollTop = 0
    reading = true
    moved(topic.from)
    if (focus) heading.focus({preventScroll: true})
    return true
  }

  return {
    mount(view) {
      panel?.remove()
      returnButton?.remove()
      editor = view
      mode = doc = undefined
      reading = false
      panel = element("div", "", "md-structure-panel")
      panel.hidden = true
      panel.addEventListener("click", event => {
        const link = event.target.closest("a")
        if (!link) return
        event.preventDefault()
        if (/^(?:https?:\/\/|mailto:|tel:)/i.test(link.getAttribute("href") || "")) openLink(link.href)
      })
      returnButton = element("button", "返回讲义", "md-structure-return")
      returnButton.hidden = true
      returnButton.onclick = () => show(editor.state.selection.main.head, true)
      editor.dom.after(panel, returnButton)
    },
    setMode(next, offset, blocked) {
      // The editable Structure preset is rendered in the editor itself.
      next = next === "mosaic" ? next : undefined
      if (mode === next) return
      mode = next
      if (!mode) {
        const wasReading = reading
        hide()
        if (wasReading) edit(offset, false)
        if (returnButton) {
          returnButton.hidden = true
          delete returnButton.dataset.restore
        }
      } else if (blocked) {
        returnButton.dataset.restore = "true"
      } else {
        show(offset)
      }
    },
    reveal(offset, search) {
      if (!reading) return false
      if (!search) return show(offset, true)
      hide()
      returnButton.hidden = false
      return false
    },
    ink(blocked) {
      if (!mode || !editor) return
      if (blocked && reading) {
        const offset = topics[index].from
        hide()
        edit(offset, false)
        returnButton.hidden = true
        returnButton.dataset.restore = "true"
      } else if (!blocked && returnButton.dataset.restore) {
        delete returnButton.dataset.restore
        show(editor.state.selection.main.head)
      }
    },
    get isReading() { return reading }
  }
}
