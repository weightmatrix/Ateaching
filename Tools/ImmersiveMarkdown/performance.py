"""[暂时] macOS 普通 Markdown 沉浸编辑诊断。"""
from pathlib import Path
import shutil
import subprocess
import tempfile

tools = Path(__file__).resolve().parent
root = tools.parents[1]


def run(args, **options):
    result = subprocess.run(args, cwd=tools, capture_output=True, text=True, timeout=180, **options)
    if result.returncode:
        raise RuntimeError(f"退出码 {result.returncode}，{result.stderr[-800:]}")
    return result.stdout


def diagnose(folder):
    bundle = folder / "bundle"
    shutil.copytree(root / "ATeaching/ImmersiveMarkdown.bundle", bundle)
    source = (tools / "editor.js").read_text()
    for target, replacement in [
        ("  compute(view) {", '  compute(view) { return measured("preview", () => this.computeProbe(view)) }\n  computeProbe(view) {'),
        ("isImageOnlyParagraph = paragraph => isImageOnlyText(state.sliceDoc(paragraph.from, paragraph.to))",
         'isImageOnlyParagraph = paragraph => measured("image", () => isImageOnlyText(state.sliceDoc(paragraph.from, paragraph.to)))')
    ]:
        if source.count(target) != 1:
            raise ValueError("诊断定位失败 " + target)
        source = source.replace(target, replacement)
    run(["node_modules/.bin/esbuild", "--bundle", "--minify", "--loader:.woff2=file",
         "--loader:.woff=file", "--loader:.ttf=file", "--asset-names=fonts/[name]",
         "--outfile=" + str(bundle / "editor.js")], input=source + "\n" + (tools / "performance.js").read_text())
    probe = folder / "probe"
    run(["swiftc", "-O", "Performance.swift", "-o", probe])
    return run([probe, bundle / "index.html", root / "李知本·授课·说明书.md"])


def publish(name, content):
    path = root / name
    if path.exists() and path.stat().st_size > 256 * 1024:
        print(name, "超限，覆盖旧记录")
    with tempfile.NamedTemporaryFile(dir=root, delete=False, mode="w") as output:
        output.write(content)
    Path(output.name).replace(path)


report = """# [暂时] 普通 Markdown 沉浸编辑诊断

macOS 独立 WKWebView，单位 ms。每组打开 3 次，其余每项 20 次。连续与分段样本等长，每十行将一个标点换成换行。尾部取最后非空行末，列表首、中取标记后的正文。输入和删除使用 CodeMirror 事务，跳转测 reveal 同步调用。装饰包含图片判断，解析统计 ParseContext.work。打开仅三次，P95 等于最大值。WebKit 计时精度有限，零值可能低于分辨率。Swift 仅模拟增量回写。未计入实际输入法、异步绘制、App 保存及云端读写。

"""
try:
    with tempfile.TemporaryDirectory() as temp:
        report += diagnose(Path(temp))
except Exception as error:
    report += "诊断失败 " + str(error)
    raise
finally:
    publish("检测.md", report)
    publish("诊断.md", report)
