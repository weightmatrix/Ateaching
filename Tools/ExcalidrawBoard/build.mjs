import { build } from "esbuild";
import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const outDir = path.resolve(root, "../../ATeaching/ExcalidrawBoard.bundle");
fs.mkdirSync(outDir, { recursive: true });

await build({
  entryPoints: [path.join(root, "board.jsx")],
  bundle: true,
  minify: true,
  format: "iife",
  platform: "browser",
  target: ["safari16"],
  define: {
    "process.env.NODE_ENV": '"production"',
    "process.env.IS_PREACT": '"false"',
  },
  loader: {
    ".js": "jsx",
    ".jsx": "jsx",
    ".woff2": "file",
    ".woff": "file",
    ".ttf": "file",
    ".svg": "dataurl",
    ".png": "dataurl",
  },
  assetNames: "assets/[name]",
  outfile: path.join(outDir, "board.js"),
});

// 复制 Excalidraw 离线静态资源（字体、locale 等）
const excalidrawDist = path.join(root, "node_modules/@excalidraw/excalidraw/dist");
const assetsSrc = path.join(excalidrawDist, "excalidraw-assets");
const assetsDst = path.join(outDir, "excalidraw-assets");
if (fs.existsSync(assetsSrc)) {
  fs.rmSync(assetsDst, { recursive: true, force: true });
  fs.cpSync(assetsSrc, assetsDst, { recursive: true });
}

// 复制 Excalidraw 样式（若存在独立 css）
const cssCandidates = [
  path.join(excalidrawDist, "excalidraw.production.min.css"),
  path.join(excalidrawDist, "prod/index.css"),
  path.join(excalidrawDist, "index.css"),
];
let cssLink = "";
for (const c of cssCandidates) {
  if (fs.existsSync(c)) {
    fs.copyFileSync(c, path.join(outDir, "excalidraw.css"));
    cssLink = '<link rel="stylesheet" href="./excalidraw.css" />';
    break;
  }
}

const html = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>物理画图</title>
  ${cssLink}
  <style>
    html, body, #root {
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      overflow: hidden;
      background: #ffffff;
    }
  </style>
  <script>
    window.EXCALIDRAW_ASSET_PATH = "ateaching-board://app/";
  </script>
</head>
<body>
  <div id="root"></div>
  <script src="./board.js"></script>
</body>
</html>
`;
fs.writeFileSync(path.join(outDir, "index.html"), html, "utf8");

const notices = `Third-Party Open Source Notices (Commercial Use Permitted)
- @excalidraw/excalidraw: MIT License
- react / react-dom: MIT License
`;
fs.writeFileSync(path.join(outDir, "THIRD-PARTY-NOTICES.txt"), notices, "utf8");
console.log("ExcalidrawBoard.bundle built successfully.");
