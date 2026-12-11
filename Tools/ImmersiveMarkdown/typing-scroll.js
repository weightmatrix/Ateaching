import {EditorView, ViewPlugin} from "@codemirror/view"
import {Transaction} from "@codemirror/state"

// Add a bottom margin only while CodeMirror is handling a typing reveal.
export const typingScroll = ViewPlugin.fromClass(class {
  pending = false
  revealing = false

  update({transactions}) {
    for (const tr of transactions) {
      if (tr.scrollIntoView) {
        const event = tr.annotation(Transaction.userEvent)
        this.pending = event === "input.classroom.enter.reveal" ||
          tr.docChanged && (event === "input" || tr.isUserEvent("input.type") ||
                           tr.isUserEvent("input.classroom.enter"))
      } else if (tr.selection) {
        this.pending = false
      }
    }
  }
}, {
  provide: plugin => [
    EditorView.scrollHandler.of((view, range, target) => {
      const state = view.plugin(plugin)
      if (state) {
        state.revealing = state.pending && target.y === "nearest" &&
          range.head === view.state.selection.main.head
        state.pending = false
      }
      return false
    }),
    EditorView.scrollMargins.of(view => {
      const state = view.plugin(plugin)
      if (!state?.revealing) return null
      state.revealing = false
      const scroller = view.scrollDOM.closest(".md-structure-panel") ?? view.scrollDOM
      return {bottom: Math.min(view.defaultLineHeight * 2.5, scroller.clientHeight * 0.2)}
    })
  ]
})
