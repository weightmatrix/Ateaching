// 只遍历可能承载标题、列表项、引用的块级容器，跳过段落与标题内部的海量行内节点。
const blockContainers = new Set(["Document", "BulletList", "OrderedList", "ListItem", "Blockquote", "Task"])

export function walkLectureBlocks(tree, visit) {
  const ancestors = [tree.type?.name || "Document"]
  const walk = (node, base) => {
    const children = node.children
    if (!children) return
    for (let i = 0; i < children.length; i++) {
      const child = children[i]
      if (!child || !child.type || !child.positions && !child.children) continue
      const from = base + node.positions[i]
      const to = from + child.length
      const name = child.type.name
      const skipChildren = visit(name, from, to, ancestors)
      if (!skipChildren && blockContainers.has(name)) {
        ancestors.push(name)
        walk(child, from)
        ancestors.pop()
      }
    }
  }
  walk(tree, 0)
}
