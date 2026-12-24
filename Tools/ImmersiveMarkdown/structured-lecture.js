import {EditorSelection, Transaction} from "@codemirror/state"
import {ensureSyntaxTree, syntaxTree} from "@codemirror/language"
import {classroomListPrefix} from "./hierarchy.js"
import {stripKPTags} from "./kp-tags.js"
import {perf} from "./perf-diagnostics.js"
import {walkLectureBlocks} from "./lecture-sections.js"

const headingDepth = /^(?:ATX|Setext)Heading([1-6])$/
const layouts = new WeakMap()
const defaultRoles = ["follow", "bare", "sticky", "single", "bare",
  "multi", "multi", "multi", "multi", "multi", "multi", "multi", "follow"]
const layoutPrefix = /^[ \t]*(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)?/

let layoutState = null

function resetDocumentLayout() {
  layoutState = null
}

function resolveLayoutSections(baseSections, changes, doc) {
  const map = (pos, assoc) => changes ? changes.mapPos(pos, assoc) : pos
  const mapRow = row => {
    if (!changes) return row
    const from = map(row.from, -1)
    const to = Math.max(from, map(row.to, 1))
    return {...row, from, to}
  }
  return baseSections.map(base => {
    const section = {level: base.level}
    Object.defineProperties(section, {
      from: {enumerable: true, get() { return map(base.from, -1) }},
      title: {enumerable: true, get() {
        if (!base.level) return base.title
        const from = Math.max(0, Math.min(map(base.from, -1), doc.length))
        const line = doc.lineAt(from)
        return stripKPTags(line.text.replace(/^\s*#{1,6}\s*/, ""))
      }},
      leading: {enumerable: true, get() { return base.leading.map(mapRow) }},
      rows: {enumerable: true, get() { return base.rows.map(mapRow) }}
    })
    return section
  })
}

function buildBaseLayout(state) {
  const tree = perf.measure("layoutParse", () => ensureSyntaxTree(state, state.doc.length, 80) ?? syntaxTree(state))
  const cached = layouts.get(tree)
  if (cached) return cached
  const {doc} = state
  const entries = new Map()
  perf.measure("layoutWalk", () => walkLectureBlocks(tree, (name, from, to, ancestors) => {
    if (ancestors[ancestors.length - 1] === "Document") {
      const level = Number(headingDepth.exec(name)?.[1] ?? 0)
      if (level) {
        const line = doc.lineAt(from)
        entries.set(line.from, {level, title: stripKPTags(line.text.replace(/^\s*#{1,6}\s*/, ""))})
        if (level === 2 && line.to < doc.length) {
          const next = doc.lineAt(Math.max(from, to - 1)).to + 1
          if (next < doc.length) entries.set(next, {level: 0})
        }
        return true
      }
    }
    if (name === "ListItem" || name === "Blockquote") {
      const line = doc.lineAt(from)
      let level = 12
      if (name === "ListItem") {
        let depth = 1
        for (const parent of ancestors) {
          if (parent === "ListItem") depth++
        }
        const prefix = classroomListPrefix(line.text)
        level = 6 + (prefix?.depth ?? Math.min(5, depth))
      }
      if (!entries.get(line.from)?.level) entries.set(line.from, {level})
    }
    return false
  }))
  const sections = perf.measure("layoutSections", () => {
    const built = [{from: 0, level: 0, title: "文档开头", leading: [], rows: []}]
    let sticky, section = built[0]
    const starts = [...new Set([0, ...entries.keys()])].sort((a, b) => a - b)
    for (let index = 0; index < starts.length; index++) {
      const from = starts[index]
      const entry = entries.get(from) ?? {level: 0}
      const to = index + 1 < starts.length ? starts[index + 1] - 1 : doc.length
      const row = {...entry, from, to}
      if (entry.level === 1) sticky = undefined
      if (entry.level && entry.level <= 3) {
        if (section.rows.length) {
          section = {from, level: entry.level, title: entry.title, leading: sticky ? [sticky] : [], rows: []}
          built.push(section)
        } else {
          section.title = entry.title
          section.level = entry.level
        }
      }
      if (entry.level === 2) {
        sticky = row
        section.leading = []
      }
      section.rows.push(row)
    }
    return built
  })
  layouts.set(tree, sections)
  return sections
}

function rebuildDocumentLayout(state) {
  const base = buildBaseLayout(state)
  layoutState = {
    baseDoc: state.doc, baseSections: base, changes: null,
    doc: state.doc, tree: syntaxTree(state),
    sections: resolveLayoutSections(base, null, state.doc)
  }
  return layoutState.sections
}

function documentLayout(state) {
  const tree = syntaxTree(state)
  if (layoutState?.doc === state.doc && layoutState.tree === tree) return layoutState.sections
  return perf.measure("documentLayout", () => rebuildDocumentLayout(state))
}

// 把变更组合成从基础排版到当前文档的位置映射；结构性改动延后重建，
// 打字期间任何文档大小都只做懒映射，不再全量遍历所有行。
function shiftDocumentLayout(update) {
  if (!layoutState || layoutState.doc !== update.startState.doc) return true
  const oldDoc = update.startState.doc
  let structural = false, count = 0
  update.changes.iterChanges((fromA, toA, fromB, toB, inserted) => {
    count++
    const ins = inserted.toString()
    const removed = fromA < toA ? oldDoc.sliceString(fromA, toA) : ""
    if (/[\r\n]/.test(ins) || /[\r\n]/.test(removed)) structural = true
    const oldFirst = oldDoc.lineAt(fromA), oldLast = oldDoc.lineAt(toA)
    const newFirst = update.state.doc.lineAt(fromB), newLast = update.state.doc.lineAt(toB)
    if (layoutPrefix.exec(oldFirst.text)[0] !== layoutPrefix.exec(newFirst.text)[0]) structural = true
    if (oldFirst.number !== oldLast.number || newFirst.number !== newLast.number) structural = true
  })
  if (count > 1) structural = true
  return perf.measure("layoutShift", () => {
    const changes = layoutState.changes ? layoutState.changes.compose(update.changes) : update.changes
    layoutState = {
      ...layoutState,
      changes,
      doc: update.state.doc,
      tree: syntaxTree(update.state),
      sections: resolveLayoutSections(layoutState.baseSections, changes, update.state.doc)
    }
    return structural
  })
}

// The stack only extends through adjacent levels. Plain text is already part
// of the preceding row's source range, so it follows the same card.
function arrange(rows, roles, doc) {
  const blocks = []
  const stack = []
  let previous = 0
  for (const row of rows) {
    const role = roles[row.level] ?? "follow"
    if (role === "follow") {
      ;(stack.at(-1)?.blocks ?? blocks).push({row})
      if (row.level) previous = row.level
      continue
    }
    if (role === "bare" || role === "sticky" || role === "stickyDown") {
      stack.length = 0
      blocks.push({row, sticky: role === "sticky", attachDown: role === "stickyDown"})
    } else {
      while (stack.length && (row.level < stack.at(-1).level ||
        (row.level === stack.at(-1).level && previous !== row.level) ||
        row.level > stack.at(-1).last + 1)) stack.pop()
      let card = stack.at(-1)
      if (!card || (card.role !== role && previous !== row.level)) {
        const child = {role, level: row.level, last: row.level, blocks: []}
        ;(card?.blocks ?? blocks).push(child)
        stack.push(child)
        card = child
      }
      for (const enclosing of stack) enclosing.last = row.level
      card.blocks.push({row})
    }
    previous = row.level
  }
  return joinAdjacentEditors(attachSubtitles(blocks, doc))
}

function attachSubtitles(blocks, doc) {
  const result = []
  let subtitles = []
  for (const block of blocks) {
    if (block.attachDown) {
      subtitles.push({...block, subtitle: true})
      continue
    }
    if (subtitles.length && !block.row && block.blocks[0]?.row) {
      const [heading, ...rest] = block.blocks
      const end = Math.min(heading.row.to, doc.lineAt(heading.row.from).to)
      const tail = end < heading.row.to ? [{row: {...heading.row, from: end + 1}}] : []
      block.blocks = [{row: {...heading.row, to: end}}, ...subtitles, ...tail, ...rest]
    } else {
      result.push(...subtitles.map(item => ({row: item.row})))
    }
    subtitles = []
    result.push(block)
  }
  result.push(...subtitles.map(item => ({row: item.row})))
  return result
}

function joinAdjacentEditors(blocks) {
  const joined = []
  for (const block of blocks) {
    const last = joined.at(-1)
    if (!block.row) {
      block.blocks = joinAdjacentEditors(block.blocks)
    } else if (!block.sticky && !block.subtitle && last?.row && !last.sticky && !last.subtitle &&
        last.row.to + 1 === block.row.from) {
      last.row = {...last.row, to: block.row.to}
      continue
    }
    joined.push(block)
  }
  return joined
}

function editableRanges(blocks) {
  return blocks.flatMap(block => block.row ? [block.row] : editableRanges(block.blocks))
}

function element(tag, className, text) {
  const node = document.createElement(tag)
  node.className = className
  if (text) node.textContent = text
  return node
}

export function createStructuredLecture({createEditor, edit, moved, highlight, refreshPreview}) {
  let root, panel, page, picker, mode, frame, active, origin, settings = ""
  let edgeNav, edgeDirection = 0, edgeDistance = 0, lastEdgeWheel = 0
  let animatedTitle, flyingChip
  let roles = defaultRoles
  let leaves = [], signature, topicIndex = 0, blocked = false
  let layoutTimer = 0, refreshLeavesAll = false, pickerTitles = []

  const visible = () => panel && !panel.hidden
  function clearEdge() {
    edgeDistance = edgeDirection = lastEdgeWheel = 0
    if (edgeNav) edgeNav.hidden = true
    animatedTitle?.classList.remove("md-mosaic-title-in-map")
    animatedTitle = undefined
    flyingChip?.remove()
    flyingChip = undefined
  }

  function jump(section) {
    show(section.from, {reset: true, focus: true})
    moved(section.from)
  }

  function showTopicMap(sections, direction) {
    edgeNav.dataset.edge = direction < 0 ? "top" : "bottom"
    edgeNav.setAttribute("aria-label", direction < 0 ? "上方词条" : "下方词条")
    edgeNav.replaceChildren()
    let h1, h2, chapter, group, track, current
    for (const [index, section] of sections.entries()) {
      if (section.level === 1) {
        h1 = section
        chapter = h2 = group = track = undefined
      } else if (section.level === 2) {
        h2 = section
        group = track = undefined
      } else if (section.level === 3 && (direction < 0 ? index <= topicIndex : index >= topicIndex)) {
        if (!chapter) {
          chapter = element("section", "md-mosaic-map-chapter")
          if (h1) chapter.append(element("h2", "", h1.title))
          edgeNav.append(chapter)
        }
        if (!track) {
          group = element("section", "md-mosaic-map-section")
          if (h2) group.append(element("h3", "", h2.title))
          track = element("div", "md-mosaic-map-track")
          group.append(track)
          chapter.append(group)
        }
        const chip = element("button", "", section.title || "未命名")
        chip.type = "button"
        chip.onclick = () => jump(section)
        if (index === topicIndex) {
          chip.setAttribute("aria-current", "true")
          current = chip
        }
        track.append(chip)
      }
    }
    edgeNav.hidden = false
    edgeNav.scrollTop = direction < 0 ? edgeNav.scrollHeight : 0
    if (!current || matchMedia("(prefers-reduced-motion: reduce)").matches) return
    const line = atOffset(sections[topicIndex].from)?.view.dom.querySelector(".md-h3")
    if (!line) return
    const source = line.getBoundingClientRect(), target = current.getBoundingClientRect()
    const title = document.createRange()
    title.selectNodeContents(line)
    const glyphs = title.getBoundingClientRect()
    const panelBounds = panel.getBoundingClientRect()
    const sourceY = Math.max(panelBounds.top, Math.min(panelBounds.bottom - target.height, source.top))
    animatedTitle = line
    line.classList.add("md-mosaic-title-in-map")
    const flight = current.cloneNode(true)
    flight.className = "md-mosaic-map-flight"
    flight.inert = true
    flight.setAttribute("aria-hidden", "true")
    flight.style.cssText = "left:" + target.left + "px;top:" + target.top + "px;width:" + target.width +
      "px;height:" + target.height + "px"
    edgeNav.after(flight)
    flyingChip = flight
    current.style.visibility = "hidden"
    const animation = flight.animate([
      {transform: "translate(" + ((glyphs.width ? glyphs.left : source.left) - target.left) + "px," + (sourceY - target.top) +
        "px) scale(" + Math.max(1.16, glyphs.width / target.width) + "," +
        Math.max(1.16, source.height / target.height) + ")", opacity: 0.75},
      {transform: "none", opacity: 1}
    ], {duration: 280, easing: "cubic-bezier(.2,.75,.3,1)"})
    const finish = () => {
      flight.remove()
      if (flyingChip === flight) flyingChip = undefined
      current.style.visibility = ""
    }
    animation.onfinish = finish
    setTimeout(finish, 400)
  }

  function edgeWheel(event) {
    if (!visible() || event.ctrlKey || event.deltaY === 0 || Math.abs(event.deltaX) > Math.abs(event.deltaY)) return
    const direction = Math.sign(event.deltaY)
    const atEdge = direction < 0 ? panel.scrollTop <= 1 :
      panel.scrollTop + panel.clientHeight >= panel.scrollHeight - 1
    if (!atEdge) { clearEdge(); return }
    if (!edgeNav.hidden && edgeDirection === direction) return
    const sections = documentLayout(root.state)
    const candidate = sections.some((section, index) =>
      section.level === 3 && (direction < 0 ? index < topicIndex : index > topicIndex))
    if (!candidate) { clearEdge(); return }
    if (edgeDirection !== direction || event.timeStamp - lastEdgeWheel > 650) clearEdge()
    if (event.cancelable) event.preventDefault()
    edgeDirection = direction
    lastEdgeWheel = event.timeStamp
    const factor = event.deltaMode === 1 ? 18 : event.deltaMode === 2 ? panel.clientHeight : 1
    edgeDistance += Math.min(55, Math.abs(event.deltaY) * factor)
    if (edgeDistance < 105) return
    showTopicMap(sections, direction)
  }

  const atOffset = offset => leaves.find(leaf => offset >= leaf.from && offset <= leaf.to)
  function focusLeaf(leaf, offset, focus, typing = false) {
    if (!leaf) return
    const position = Math.max(0, Math.min(leaf.to - leaf.from, offset - leaf.from))
    if (typing) {
      leaf.view.update([leaf.view.state.update({
        selection: {anchor: position}, userEvent: "input.classroom.enter.reveal", scrollIntoView: true
      })])
    } else {
      leaf.view.dispatch({selection: {anchor: position}})
      leaf.view.dom.scrollIntoView({block: "nearest"})
    }
    if (focus) leaf.view.focus()
  }

  function destroyLeaves() {
    for (const {view} of leaves) view.destroy()
    leaves = []
    active = undefined
  }

  function transfer(leaf, transactions) {
    for (const tr of transactions) {
      if (!tr.docChanged && !tr.selection) { leaf.view.update([tr]); continue }
      origin = leaf
      const offset = leaf.from
      const changes = []
      tr.changes.iterChanges((from, to, _a, _b, insert) => changes.push({from: offset + from, to: offset + to, insert}))
      const selection = EditorSelection.create(tr.newSelection.ranges.map(range =>
        EditorSelection.range(offset + range.anchor, offset + range.head)), tr.newSelection.mainIndex)
      try {
        root.dispatch({changes, selection, userEvent: tr.annotation(Transaction.userEvent)})
      } finally {
        origin = undefined
      }
      const actual = root.state.doc.sliceString(leaf.from, leaf.to)
      if (actual === tr.newDoc.toString()) {
        leaf.view.update([tr])
      } else if (actual !== leaf.view.state.doc.toString()) {
        syncLeaf(leaf, actual)
      }
    }
  }

  function syncLeaf(leaf, content) {
    const state = leaf.view.state
    if (state.doc.toString() === content) return false
    const head = Math.max(0, Math.min(content.length, root.state.selection.main.head - leaf.from))
    leaf.view.update([state.update({
      changes: {from: 0, to: state.doc.length, insert: content},
      selection: {anchor: head}, annotations: Transaction.addToHistory.of(false)
    })])
    return true
  }

  function mountLeaf(row, parent, subtitle = false) {
    const leaf = {from: row.from, to: row.to, level: row.level}
    const container = element("div", "md-mosaic-leaf")
    if (subtitle) container.classList.add("md-mosaic-subtitle")
    container.dataset.level = row.level
    parent.append(container)
    leaf.view = createEditor(container, root.state.doc.sliceString(row.from, row.to), {
      level: row.level,
      from: () => leaf.from,
      dispatch: transactions => transfer(leaf, transactions),
      focus: () => { active = leaf; moved(leaf.from) }
    })
    leaves.push(leaf)
  }

  function appendBlocks(blocks, parent) {
    let grid
    for (const [index, block] of blocks.entries()) {
      if (block.row) {
        grid = undefined
        if (block.sticky) {
          const dock = element("div", "md-mosaic-dock")
          const next = blocks[index + 1]
          if (next?.role) {
            dock.dataset.merge = next.role === "nested" ? "multi" : next.role
            dock.dataset.level = next.level
            dock.style.setProperty("--mosaic-card-indent", "var(--layout-" + next.level + "-indent, 0px)")
          }
          parent.append(dock)
          mountLeaf(block.row, dock)
        } else mountLeaf(block.row, parent, block.subtitle)
        continue
      }
      const card = element("section", "md-mosaic-card")
      card.dataset.level = block.level
      const layoutRole = block.role === "nested" ? "multi" : block.role
      card.dataset.role = layoutRole
      if (blocks[index - 1]?.sticky) card.dataset.docked = ""
      card.style.setProperty("--mosaic-card-indent", "var(--layout-" + block.level + "-indent, 0px)")
      if (layoutRole === "multi") {
        if (!grid) {
          grid = element("div", "md-mosaic-grid")
          parent.append(grid)
        }
        grid.append(card)
      } else {
        grid = undefined
        parent.append(card)
      }
      appendBlocks(block.blocks, card)
    }
  }

  function show(offset, {focus = false, reset = false, keepTopic = false} = {}) {
    if (!mode || blocked) return
    perf.measureExternal("mosaicShow", () => showInner(offset, {focus, reset, keepTopic}))
  }

  function showInner(offset, {focus = false, reset = false, keepTopic = false} = {}) {
    if (reset) clearEdge()
    const sections = documentLayout(root.state)
    const editingDock = keepTopic && sections[topicIndex]?.leading.some(row => offset >= row.from && offset <= row.to)
    if (!editingDock) topicIndex = Math.max(0, sections.findLastIndex(section => section.from <= offset))
    let topic = sections[topicIndex]
    if (!topic) return
    const next = sections[topicIndex + 1]
    if (roles[topic.level] === "stickyDown" && next?.leading.some(row => row.from === topic.from) &&
        topic.rows.slice(1).every(row => !root.state.doc.sliceString(row.from, row.to).trim())) {
      topic = next
      topicIndex++
    }
    const leading = topic.leading.filter(row => ["sticky", "stickyDown"].includes(roles[row.level]))
    const blocks = perf.measure("arrange", () => arrange([...leading, ...topic.rows], roles, root.state.doc))
    const rows = editableRanges(blocks)
    const shape = JSON.stringify(blocks, (key, value) => ["title", "from", "to", "last"].includes(key) ? undefined : value)
    const key = shape
    if (key === signature && rows.length === leaves.length) {
      perf.measure("leafSync", () => {
        for (const [index, row] of rows.entries()) {
          const leaf = leaves[index]
          leaf.from = row.from
          leaf.to = row.to
          if (!leaf.view.composing) {
            syncLeaf(leaf, root.state.doc.sliceString(leaf.from, leaf.to))
            if (refreshLeavesAll) refreshPreview(leaf.view)
          }
        }
      })
      refreshLeavesAll = false
    } else {
      if (active?.view.composing && !reset) { schedule(); return }
      const activeView = active?.view
      const restoreFocus = focus || (activeView != null && activeView.root.activeElement === activeView.contentDOM)
      destroyLeaves()
      page.replaceChildren()
      appendBlocks(blocks, page)
      signature = key
      refreshLeavesAll = false
      if (restoreFocus) focusLeaf(atOffset(offset), offset, true)
    }
    perf.measure("picker", () => {
      const titles = sections.map(section => section.title || "未命名")
      if (pickerTitles.length !== titles.length || titles.some((title, index) => title !== pickerTitles[index])) {
        picker.replaceChildren(...titles.map((title, index) => {
          const option = element("option", "", title)
          option.value = String(index)
          return option
        }))
        pickerTitles = titles
      }
    })
    picker.value = String(topicIndex)
    panel.hidden = false
    root.dom.inert = true
    root.dom.classList.add("md-structure-source-hidden")
    if (reset) panel.scrollTop = 0
    if (focus) focusLeaf(atOffset(offset), offset, true)
  }

  function hide() {
    if (!root || !panel) return
    clearEdge()
    if (layoutTimer) {
      clearTimeout(layoutTimer)
      layoutTimer = 0
    }
    resetDocumentLayout()
    refreshLeavesAll = false
    const wasVisible = visible()
    panel.hidden = true
    root.dom.inert = false
    root.dom.classList.remove("md-structure-source-hidden")
    if (wasVisible) {
      destroyLeaves()
      page.replaceChildren()
      signature = undefined
    }
  }

  function scheduleLayoutRebuild() {
    if (layoutTimer) clearTimeout(layoutTimer)
    layoutTimer = setTimeout(() => {
      layoutTimer = 0
      if (!root || !visible()) return
      perf.measureExternal("layoutRebuild", () => rebuildDocumentLayout(root.state))
      refreshLeavesAll = true
      schedule()
    }, 90)
  }

  function schedule() {
    if (!frame) frame = requestAnimationFrame(() => {
      frame = undefined
      if (!visible()) return
      const section = documentLayout(root.state)[topicIndex]
      const offset = active ? root.state.selection.main.head : section?.from ?? 0
      show(offset, {keepTopic: true})
    })
  }

  // Run structural commands on the complete document, including the previous
  // row across a card boundary and the single shared undo history.
  function run(view, command, typing = false) {
    const leaf = leaves.find(item => item.view === view)
    if (!leaf) return false
    const before = root.state.selection.main.head
    origin = leaf
    let handled
    try { handled = command(root) } finally { origin = undefined }
    if (!handled) return false
    const offset = root.state.selection.main.head
    if (offset !== before) requestAnimationFrame(() => focusLeaf(atOffset(offset), offset, true, typing))
    return true
  }

  return {
    mount(view) {
      hide()
      panel?.remove()
      edgeNav?.remove()
      root = view
      mode = undefined
      signature = undefined
      pickerTitles = []
      resetDocumentLayout()
      panel = element("div", "md-structure-panel")
      panel.dataset.layout = document.documentElement.dataset.mosaicLayout || "standard"
      panel.hidden = true
      panel.addEventListener("wheel", edgeWheel, {passive: false})
      panel.addEventListener("scroll", () => {
        if (edgeDirection < 0 && panel.scrollTop > 1 ||
            edgeDirection > 0 && panel.scrollTop + panel.clientHeight < panel.scrollHeight - 1) clearEdge()
        moved()
      }, {passive: true})
      panel.addEventListener("keydown", event => { if (event.key === "Escape") clearEdge() })
      const guide = element("nav", "md-structure-guide")
      picker = element("select", "")
      picker.setAttribute("aria-label", "选择词条")
      picker.onchange = () => {
        const topic = documentLayout(root.state)[Number(picker.value)]
        show(topic.from, {reset: true})
        moved(topic.from)
      }
      guide.append(picker)
      page = element("article", "md-structure-page")
      panel.append(guide, page)
      edgeNav = element("nav", "md-mosaic-edge-nav")
      edgeNav.hidden = true
      edgeNav.addEventListener("keydown", event => { if (event.key === "Escape") { clearEdge(); picker.focus() } })
      root.dom.after(panel, edgeNav)
    },
    viewport() {
      if (!visible() || !leaves.length) return null
      const top = panel.getBoundingClientRect().top
      let nearest
      for (const leaf of leaves) {
        const rect = leaf.view.dom.getBoundingClientRect()
        if (rect.bottom <= top) continue
        if (!nearest || rect.top < nearest.rect.top) nearest = {leaf, rect}
      }
      const leaf = nearest?.leaf ?? leaves[leaves.length - 1]
      const contentTop = leaf.view.documentTop
      const block = leaf.view.lineBlockAtHeight(Math.max(0, top - contentTop))
      const caret = leaf.view.coordsAtPos(block.from, 1)
      return {offset: leaf.from + block.from, inset: top - (caret?.top ?? contentTop + block.top)}
    },
    restoreViewport(offset, inset) {
      if (!visible()) return
      const leaf = atOffset(offset)
      if (!leaf) return
      const localOffset = offset - leaf.from
      const block = leaf.view.lineBlockAt(localOffset)
      const caret = leaf.view.coordsAtPos(localOffset, 1)
      const top = caret?.top ?? leaf.view.documentTop + block.top
      panel.scrollTop += top - panel.getBoundingClientRect().top + inset
    },
    configure(properties) {
      const rootEl = document.documentElement
      const layout = properties["--mosaic-layout"] || "standard"
      rootEl.dataset.mosaicLayout = layout
      if (panel) {
        panel.dataset.layout = layout
        if (properties["--mosaic-top-accent"]) panel.dataset.topAccent = "1"
        else delete panel.dataset.topAccent
      }
      for (let lv = 1; lv <= 6; lv++) {
        const badge = properties["--lecture-badge-" + lv]
        if (badge && badge !== "off") rootEl.dataset["badge" + lv] = badge
        else delete rootEl.dataset["badge" + lv]
      }
      const next = properties["--mosaic-roles"] ?? ""
      if (next === settings) return
      settings = next
      roles = next ? ["follow", ...next.split(" ")] : defaultRoles
      signature = undefined
      schedule()
    },
    setMode(next, offset, inkBlocked) {
      const enabled = next === "mosaic"
      if (mode === enabled && blocked === inkBlocked && (!enabled || blocked || visible())) return
      mode = enabled
      blocked = inkBlocked
      if (mode && !blocked) show(offset, {reset: true})
      else {
        const wasVisible = visible()
        hide()
        if (wasVisible) edit(offset, false)
      }
    },
    refresh(effect) {
      if (!visible()) return
      for (const leaf of leaves) leaf.view.dispatch({effects: effect})
    },
    update(update) {
      if (!visible() || !update.docChanged && syntaxTree(update.startState) === syntaxTree(update.state)) return
      perf.measure("structuredUpdate", () => {
        if (update.docChanged) {
          clearEdge()
          let structural = false
          try { structural = shiftDocumentLayout(update) } catch { structural = true }
          if (structural) {
            refreshLeavesAll = true
            scheduleLayoutRebuild()
          }
          for (const leaf of leaves) {
            leaf.from = update.changes.mapPos(leaf.from, origin === leaf ? -1 : 1)
            leaf.to = Math.max(leaf.from, update.changes.mapPos(leaf.to, origin === leaf ? 1 : -1))
          }
        } else if (syntaxTree(update.startState) !== syntaxTree(update.state)) {
          refreshLeavesAll = true
          documentLayout(update.state)
        }
      })
      schedule()
    },
    reveal(offset, from, to) {
      if (!visible()) return false
      ensureSyntaxTree(root.state, Math.min(root.state.doc.length, offset + 4096), 150)
      show(offset, {focus: true})
      this.highlight(from, to)
      const leaf = atOffset(offset)
      const document = root.state.doc
      const local = leaf && offset - leaf.from
      if (leaf) {
        let stopped = false
        let rafId = 0
        let remaining = 4
        const stop = () => {
          if (stopped) return
          stopped = true
          if (rafId) { cancelAnimationFrame(rafId); rafId = 0 }
          clearTimeout(timer)
          panel.removeEventListener("wheel", stop, true)
          panel.removeEventListener("pointerdown", stop, true)
          panel.removeEventListener("keydown", stop, true)
          page.removeEventListener("load", onMedia, true)
          page.removeEventListener("error", onMedia, true)
        }
        const align = () => {
          if (stopped) return
          leaf.view.requestMeasure({
            read(view) {
              return view.coordsAtPos(local, 1)
            },
            write(rect, view) {
              if (stopped || !visible() || root.state.doc !== document || !leaves.includes(leaf) ||
                  view.state.selection.main.head !== local) {
                stop()
                return
              }
              if (rect) {
                const bounds = panel.getBoundingClientRect()
                const delta = (rect.top + rect.bottom - bounds.top - bounds.bottom) / 2
                if (Math.abs(delta) > 12) {
                  panel.scrollTop += delta
                  moved(offset)
                }
              }
              if (remaining > 0) {
                remaining--
                rafId = requestAnimationFrame(() => { rafId = 0; align() })
              }
            }
          })
        }
        const onMedia = event => {
          if (event.target?.tagName !== "IMG" || stopped) return
          remaining = Math.max(remaining, 1)
          align()
        }
        panel.addEventListener("wheel", stop, {capture: true, passive: true})
        panel.addEventListener("pointerdown", stop, {capture: true, passive: true})
        panel.addEventListener("keydown", stop, {capture: true, passive: true})
        page.addEventListener("load", onMedia, true)
        page.addEventListener("error", onMedia, true)
        const timer = setTimeout(stop, 600)
        align()
      }
      moved(offset)
      return true
    },
    highlight(from, to) {
      if (!visible()) return false
      for (const leaf of leaves) {
        const start = Math.max(leaf.from, from)
        const end = Math.min(leaf.to, to)
        if (start < end) highlight(leaf.view, start - leaf.from, end - leaf.from)
        else highlight(leaf.view, -1, -1)
      }
      return true
    },
    ink(next) {
      this.setMode(mode ? "mosaic" : undefined, root.state.selection.main.head, next)
    },
    run,
    navigate(direction) {
      if (!visible() || active?.view.composing) return false
      const sections = documentLayout(root.state)
      for (let index = topicIndex + direction; index >= 0 && index < sections.length; index += direction) {
        if (sections[index].level === 3) { jump(sections[index]); break }
      }
      return true
    },
    get isReading() { return visible() },
    focus() {
      if (!visible()) return false
      const offset = root.state.selection.main.head
      focusLeaf(atOffset(offset), offset, true)
      return true
    }
  }
}
