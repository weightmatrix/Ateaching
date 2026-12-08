// 内置物理教学常用元件库（Excalidraw LibraryItem 格式，MIT 可商用）
let seedCounter = 1000;
const nextSeed = () => ++seedCounter;

function baseEl(overrides) {
  return {
    id: `phy_${nextSeed()}`,
    type: "rectangle",
    x: 0,
    y: 0,
    width: 60,
    height: 40,
    angle: 0,
    strokeColor: "#1e1e1e",
    backgroundColor: "transparent",
    fillStyle: "solid",
    strokeWidth: 2,
    strokeStyle: "solid",
    roughness: 0,
    opacity: 100,
    groupIds: [],
    frameId: null,
    roundness: null,
    seed: nextSeed(),
    version: 1,
    versionNonce: nextSeed(),
    isDeleted: false,
    boundElements: null,
    updated: Date.now(),
    link: null,
    locked: false,
    ...overrides,
  };
}

function lineEl(points, overrides = {}) {
  const xs = points.map((p) => p[0]);
  const ys = points.map((p) => p[1]);
  return baseEl({
    type: "line",
    x: 0,
    y: 0,
    width: Math.max(...xs) - Math.min(...xs),
    height: Math.max(...ys) - Math.min(...ys),
    points,
    ...overrides,
  });
}

function arrowEl(points, overrides = {}) {
  const xs = points.map((p) => p[0]);
  const ys = points.map((p) => p[1]);
  return baseEl({
    type: "arrow",
    x: 0,
    y: 0,
    width: Math.max(...xs) - Math.min(...xs),
    height: Math.max(...ys) - Math.min(...ys),
    points,
    startArrowhead: null,
    endArrowhead: "arrow",
    ...overrides,
  });
}

function textEl(text, x, y, overrides = {}) {
  return baseEl({
    type: "text",
    x,
    y,
    width: Math.max(20, text.length * 14),
    height: 24,
    text,
    fontSize: 18,
    fontFamily: 2,
    textAlign: "center",
    verticalAlign: "middle",
    baseline: 16,
    containerId: null,
    originalText: text,
    lineHeight: 1.25,
    ...overrides,
  });
}

function makeItem(id, name, elements) {
  const gid = `grp_${id}`;
  return {
    id,
    status: "published",
    name,
    created: Date.now(),
    elements: elements.map((el) => ({ ...el, groupIds: [gid] })),
  };
}

export const PHYSICS_LIBRARY_ITEMS = [
  makeItem("phy-incline", "斜面与滑块", [
    lineEl([[0, 100], [180, 100], [180, 0], [0, 100]]),
    baseEl({ type: "rectangle", x: 75, y: 26, width: 42, height: 28, angle: -0.507, backgroundColor: "#e9ecef" }),
  ]),
  makeItem("phy-spring", "弹簧", [
    lineEl([
      [0, 15], [16, 15], [22, 0], [32, 30], [42, 0], [52, 30],
      [62, 0], [72, 30], [82, 0], [92, 30], [98, 15], [116, 15],
    ]),
  ]),
  makeItem("phy-pulley", "定滑轮", [
    baseEl({ type: "ellipse", x: 0, y: 20, width: 44, height: 44 }),
    baseEl({ type: "ellipse", x: 19, y: 39, width: 6, height: 6, backgroundColor: "#1e1e1e" }),
    lineEl([[22, 0], [22, 42]]),
    lineEl([[0, 42], [0, 105]]),
    lineEl([[44, 42], [44, 105]]),
  ]),
  makeItem("phy-axes", "直角坐标系", [
    arrowEl([[0, 110], [180, 110]]),
    arrowEl([[20, 130], [20, 0]]),
    textEl("x", 172, 114),
    textEl("y", 2, 0),
    textEl("O", 4, 114),
  ]),
  makeItem("phy-resistor", "定值电阻", [
    lineEl([[0, 16], [24, 16]]),
    baseEl({ type: "rectangle", x: 24, y: 4, width: 56, height: 24 }),
    lineEl([[80, 16], [104, 16]]),
    textEl("R", 42, -22),
  ]),
  makeItem("phy-battery", "直流电源", [
    lineEl([[0, 24], [32, 24]]),
    lineEl([[32, 4], [32, 44]], { strokeWidth: 2 }),
    lineEl([[44, 14], [44, 34]], { strokeWidth: 4 }),
    lineEl([[44, 24], [76, 24]]),
    textEl("E, r", 24, -22),
  ]),
  makeItem("phy-switch", "开关", [
    lineEl([[0, 20], [26, 20]]),
    baseEl({ type: "ellipse", x: 24, y: 17, width: 6, height: 6 }),
    lineEl([[29, 18], [58, 4]]),
    baseEl({ type: "ellipse", x: 58, y: 17, width: 6, height: 6 }),
    lineEl([[64, 20], [90, 20]]),
  ]),
  makeItem("phy-ammeter", "电流表", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("A", 30, 10),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-voltmeter", "电压表", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("V", 30, 10),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-convex-lens", "凸透镜与主光轴", [
    lineEl([[0, 60], [220, 60]], { strokeStyle: "dashed", strokeWidth: 1 }),
    arrowEl([[110, 10], [110, 110]], { startArrowhead: "arrow", endArrowhead: "arrow" }),
  ]),
  makeItem("phy-force-vec", "受力箭头 F", [
    arrowEl([[0, 0], [90, 0]], { strokeColor: "#e03131", strokeWidth: 2 }),
    textEl("F", 38, -26, { strokeColor: "#e03131" }),
  ]),
];
