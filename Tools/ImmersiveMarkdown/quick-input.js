import {EditorSelection, EditorState} from "@codemirror/state"

let singleRules = [], pairRules = []

export function configureQuickInput(settings) {
  singleRules = settings.singleRules.filter(rule => rule.trigger && rule.replacement !== rule.trigger)
    .sort((a, b) => b.trigger.length - a.trigger.length)
  pairRules = settings.pairRules.filter(rule => rule.openTrigger && rule.closeTrigger &&
    (rule.openTrigger !== rule.openReplacement || rule.closeTrigger !== rule.closeReplacement))
    .sort((a, b) => b.closeTrigger.length - a.closeTrigger.length || b.openTrigger.length - a.openTrigger.length)
}

function replacement(doc, caret) {
  if (!singleRules.length && !pairRules.length) return null
  const start = Math.max(0, caret - 8192)
  const prefix = doc.sliceString(start, caret)
  for (const rule of pairRules) {
    if (!prefix.endsWith(rule.closeTrigger)) continue
    const close = prefix.length - rule.closeTrigger.length
    const open = prefix.slice(0, close).lastIndexOf(rule.openTrigger)
    if (open < 0) continue
    const content = prefix.slice(open + rule.openTrigger.length, close)
    return {from: start + open, to: caret, insert: rule.openReplacement + content + rule.closeReplacement}
  }
  for (const rule of singleRules) {
    if (prefix.endsWith(rule.trigger)) {
      return {from: caret - rule.trigger.length, to: caret, insert: rule.replacement}
    }
  }
  return null
}

function expand(doc, selection) {
  if (selection.ranges.length !== 1 || !selection.main.empty) return null
  const change = replacement(doc, selection.main.head)
  return change && {changes: change, selection: EditorSelection.cursor(change.from + change.insert.length)}
}

export const quickInput = EditorState.transactionFilter.of(tr => {
  if (!tr.docChanged || !tr.isUserEvent("input") || tr.isUserEvent("input.type.compose") || tr.isUserEvent("input.quick") || tr.isUserEvent("input.image") || tr.isUserEvent("input.hierarchy")) return tr
  const expansion = expand(tr.newDoc, tr.newSelection)
  return expansion ? [tr, {...expansion, sequential: true}] : tr
})

export function finishQuickInputComposition(view) {
  const expansion = expand(view.state.doc, view.state.selection)
  if (expansion) view.dispatch({...expansion, userEvent: "input.quick"})
}
