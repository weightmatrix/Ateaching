import {build} from "esbuild"
import {readFileSync} from "node:fs"
import {readFile} from "node:fs/promises"
import {seekVisibleChildren} from "./highlight-source.mjs"

const visibleHighlight = {
  name: "visible-highlight",
  setup(builder) {
    builder.onLoad({filter: /\/@lezer\/highlight\/dist\/index\.js$/}, async ({path}) => {
      return {contents:seekVisibleChildren(await readFile(path, "utf8"))}
    })
  }
}

const output = process.argv[2]
const input = output
  ? {stdin:{contents:readFileSync(0, "utf8"), resolveDir:process.cwd()}}
  : {entryPoints:["editor.js"]}
await build({
  ...input, bundle:true, minify:true, legalComments:"linked",
  loader:{".woff2":"file", ".woff":"file", ".ttf":"file"},
  assetNames:"fonts/[name]", plugins:[visibleHighlight],
  outfile:output ?? "../../ATeaching/ImmersiveMarkdown.bundle/editor.js"
})
