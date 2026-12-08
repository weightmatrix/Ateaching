import {ChangeSet} from "@codemirror/state"

function numbered(text) {
  text = text.replace(/\r$/, "")

  if (text.startsWith("#")) return null
  const match = /^( *)(.*?)(\d+)\. (.*)$/.exec(text)
  if (!match || !Number.isSafeInteger(Number(match[3]))) return null
  return {indent: match[1], key: match[1] + match[2], number: Number(match[3]), offset: match[1].length + match[2].length, digits: match[3]}
}

function changeHierarchy(text, shift) {
  const heading = /^(#{1,6}) /.exec(text)?.[0]
  if (heading) {
    const level = heading.length - 1
    return {old: heading.length, prefix: shift ? "#".repeat(Math.max(1, level - 1)) + " " : level === 6 ? "- " : "#".repeat(level + 1) + " "}
  }
  const bullet = /^( *)- /.exec(text)
  if (bullet) {
    const indent = bullet[1].length
    return {old: indent + 2, prefix: shift && !indent ? "###### " : " ".repeat(Math.max(0, indent + (shift ? -2 : 2))) + "- "}
  }
  const item = numbered(text)
  if (item) {
    return {old: item.indent.length, prefix: " ".repeat(Math.max(0, item.indent.length + (shift ? -2 : 2))), item}
  }
  const indent = /^ */.exec(text)[0]
  return {old: indent.length, prefix: shift ? "###### " : indent + "- "}
}

export function hierarchyTab(shift, options = {}) {
  return view => {
    if (view.composing || view.state.readOnly) return false
    const {state} = view
    const {from, to, empty} = state.selection.main
    const first = state.doc.lineAt(from)
    const last = state.doc.lineAt(Math.max(from, to - 1))
    const isProtected = options.isProtectedH3Line
    if (isProtected) {
      if (empty && isProtected(first.number)) {
        if (shift) {
          const insert = "## \n"
          view.dispatch({
            changes: {from: first.from, to: first.from, insert},
            selection: {anchor: first.from + 3},
            userEvent: "input.hierarchy", scrollIntoView: true
          })
        } else {
          const insert = "\n#### "
          view.dispatch({
            changes: {from: first.to, to: first.to, insert},
            selection: {anchor: first.to + insert.length},
            userEvent: "input.hierarchy", scrollIntoView: true
          })
        }
        return true
      }
      if (!empty) {
        for (let row = first.number; row <= last.number; row++) {
          if (isProtected(row)) {
            options.onProtectedBatchBlocked?.()
            return true
          }
        }
      }
    }
    const changes = []
    let caret = from
    let numberedMove
    for (let row = first.number; row <= last.number; row++) {
      const line = state.doc.line(row)
      const action = changeHierarchy(line.text.replace(/\r$/, ""), shift)
      if (line.text.slice(0, action.old) === action.prefix) continue
      changes.push({from: line.from, to: line.from + action.old, insert: action.prefix})
      if (empty) {
        caret = line.from + action.prefix.length + Math.max(0, from - line.from - action.old)
        if (action.item) numberedMove = {line, old: action.item, key: action.prefix + action.item.key.slice(action.old)}
      }
    }
    if (!changes.length) return true
    const hierarchy = state.changes(changes)
    const doc = hierarchy.apply(state.doc)
    const digits = []
    const renumber = (line, item, number) => {
      const insert = String(number)
      if (item.number !== number) digits.push({from: line.from + item.offset, to: line.from + item.offset + item.digits.length, insert})
    }
    const adjustSelection = empty ? {anchor: caret} : {anchor: first.from, head: hierarchy.mapPos(last.to + (last.number < state.doc.lines ? 1 : 0), 1)}
    if (numberedMove) {
      const {line, old, key} = numberedMove
      let next = 1
      for (let row = line.number - 1; row >= 1; row--) {
        const candidate = numbered(doc.line(row).text)
        if (candidate?.key === key) { next = candidate.number + 1; break }
      }
      const moved = doc.line(line.number)
      renumber(moved, numbered(moved.text), next++)
      let oldNext = old.number + 1
      let oldRun = true, newRun = true
      for (let row = line.number + 1; row <= doc.lines && (oldRun || newRun); row++) {
        const current = doc.line(row)
        const item = numbered(current.text)
        oldRun = oldRun && item?.key === old.key && item.number === oldNext
        newRun = newRun && item?.key === key
        if (oldRun) renumber(current, item, oldNext++ - 1)
        if (newRun) renumber(current, item, next++)
      }
    } else if (!empty) {
      let key, next
      for (let row = 1; row <= doc.lines; row++) {
        const line = doc.line(row)
        const item = numbered(line.text)
        if (!item || item.key !== key) {
          key = item?.key
          next = item?.number
        }
        if (item) renumber(line, item, next++)
      }
    }
    const numberingChanges = digits.length ? ChangeSet.of(digits, doc.length) : null
    const map = pos => numberingChanges?.mapPos(pos, 1) ?? pos
    view.dispatch({
      changes: numberingChanges ? hierarchy.compose(numberingChanges) : hierarchy,
      selection: {anchor: map(adjustSelection.anchor), head: map(adjustSelection.head ?? adjustSelection.anchor)},
      userEvent: "input.hierarchy", scrollIntoView: true
    })
    return true
  }
}
