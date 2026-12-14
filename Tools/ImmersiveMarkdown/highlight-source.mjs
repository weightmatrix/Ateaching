// @lezer/highlight 1.2.5 (MIT) walks past preceding siblings one at a time.
// Descend via the balanced tree instead. Keep overlay logic unchanged.
export function seekVisibleChildren(source) {
  const target = "else if (cursor.firstChild()) {"
  if (source.split(target).length !== 2) throw Error("请核对新版 Lezer 高亮遍历接口")
  return source.replace(target, "else if (cursor.childAfter(from)) {")
}
