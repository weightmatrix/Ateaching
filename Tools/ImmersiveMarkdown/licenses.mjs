import {readFileSync, writeFileSync, readdirSync, existsSync} from "node:fs"
import {join} from "node:path"

const root = "node_modules"
const packageNames = readdirSync(root).filter(name => !name.startsWith(".")).flatMap(name =>
  name.startsWith("@") ? readdirSync(join(root, name)).map(child => name + "/" + child) : [name]
)
const notices = packageNames.filter(name => name !== "esbuild" && !name.startsWith("@esbuild/")).sort().map(name => {
  const directory = join(root, name)
  const file = ["LICENSE", "LICENSE.md", "LICENSE.txt", "COPYING"].find(file => existsSync(join(directory, file)))
  if (!file) throw new Error("Missing license for " + name)
  const {version} = JSON.parse(readFileSync(join(directory, "package.json"), "utf8"))
  return name + " " + version + "\n\n" + readFileSync(join(directory, file), "utf8").trim()
})
writeFileSync("../../ATeaching/ImmersiveMarkdown.bundle/THIRD-PARTY-NOTICES.txt", notices.join("\n\n---\n\n") + "\n")
