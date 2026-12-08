// 高中物理全套教学元件库（Excalidraw LibraryItem 格式，MIT 可商用）
let seedCounter = 2000;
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
    width: Math.max(18, text.length * 13),
    height: 22,
    text,
    fontSize: 16,
    fontFamily: 2,
    textAlign: "center",
    verticalAlign: "middle",
    baseline: 15,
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

function hatchGround(x1, x2, y, step = 16) {
  const lines = [lineEl([[x1, y], [x2, y]])];
  for (let x = x1 + 6; x <= x2 - 4; x += step) {
    lines.push(lineEl([[x, y], [x - 8, y + 10]], { strokeWidth: 1 }));
  }
  return lines;
}

function magneticGrid(cols, rows, symbol, gap = 34) {
  const els = [];
  for (let r = 0; r < rows; r++) {
    for (let c = 0; c < cols; c++) {
      els.push(textEl(symbol, c * gap, r * gap, { fontSize: 18, strokeColor: "#1971c2" }));
    }
  }
  return els;
}

export const PHYSICS_LIBRARY_ITEMS = [
  // ========== 一、力学与运动学 ==========
  makeItem("phy-ground-block", "水平面与木块", [
    ...hatchGround(0, 180, 60),
    baseEl({ type: "rectangle", x: 64, y: 24, width: 52, height: 36, backgroundColor: "#e9ecef" }),
    textEl("m", 80, 32),
  ]),
  makeItem("phy-incline", "斜面与滑块", [
    lineEl([[0, 100], [180, 100], [180, 0], [0, 100]]),
    baseEl({ type: "rectangle", x: 75, y: 26, width: 42, height: 28, angle: -0.507, backgroundColor: "#e9ecef" }),
    textEl("θ", 34, 78, { fontSize: 14 }),
  ]),
  makeItem("phy-wall-spring", "墙面与水平弹簧", [
    lineEl([[0, 0], [0, 60]]),
    lineEl([[0, 10], [-8, 18]], { strokeWidth: 1 }),
    lineEl([[0, 26], [-8, 34]], { strokeWidth: 1 }),
    lineEl([[0, 42], [-8, 50]], { strokeWidth: 1 }),
    lineEl([
      [0, 30], [16, 30], [22, 16], [32, 44], [42, 16], [52, 44],
      [62, 16], [72, 44], [82, 16], [92, 44], [98, 30], [114, 30],
    ]),
    baseEl({ type: "rectangle", x: 114, y: 12, width: 38, height: 36, backgroundColor: "#e9ecef" }),
  ]),
  makeItem("phy-spring-h", "水平弹簧", [
    lineEl([
      [0, 15], [16, 15], [22, 0], [32, 30], [42, 0], [52, 30],
      [62, 0], [72, 30], [82, 0], [92, 30], [98, 15], [116, 15],
    ]),
  ]),
  makeItem("phy-spring-v", "竖直弹簧", [
    lineEl([
      [15, 0], [15, 16], [0, 22], [30, 32], [0, 42], [30, 52],
      [0, 62], [30, 72], [0, 82], [30, 92], [15, 98], [15, 116],
    ]),
  ]),
  makeItem("phy-pulley-fixed", "定滑轮", [
    lineEl([[0, 0], [44, 0]]),
    lineEl([[22, 0], [22, 42]]),
    baseEl({ type: "ellipse", x: 0, y: 20, width: 44, height: 44 }),
    baseEl({ type: "ellipse", x: 19, y: 39, width: 6, height: 6, backgroundColor: "#1e1e1e" }),
    lineEl([[0, 42], [0, 108]]),
    lineEl([[44, 42], [44, 108]]),
  ]),
  makeItem("phy-pulley-movable", "动滑轮", [
    lineEl([[0, 0], [0, 58]]),
    lineEl([[44, 0], [44, 58]]),
    baseEl({ type: "ellipse", x: 0, y: 36, width: 44, height: 44 }),
    baseEl({ type: "ellipse", x: 19, y: 55, width: 6, height: 6, backgroundColor: "#1e1e1e" }),
    lineEl([[22, 58], [22, 106]]),
  ]),
  makeItem("phy-conveyor-h", "水平传送带", [
    baseEl({ type: "ellipse", x: 0, y: 10, width: 32, height: 32 }),
    baseEl({ type: "ellipse", x: 148, y: 10, width: 32, height: 32 }),
    lineEl([[16, 10], [164, 10]]),
    lineEl([[16, 42], [164, 42]]),
    arrowEl([[68, 26], [116, 26]], { strokeColor: "#1971c2" }),
  ]),
  makeItem("phy-pendulum", "单摆", [
    lineEl([[20, 0], [80, 0]]),
    lineEl([[50, 0], [50, 110]], { strokeStyle: "dashed", strokeWidth: 1 }),
    lineEl([[50, 0], [92, 98]]),
    baseEl({ type: "ellipse", x: 84, y: 90, width: 18, height: 18, backgroundColor: "#dee2e6" }),
  ]),
  makeItem("phy-vertical-loop", "竖直圆轨道", [
    baseEl({ type: "ellipse", x: 20, y: 0, width: 110, height: 110 }),
    lineEl([[0, 110], [150, 110]]),
    baseEl({ type: "ellipse", x: 72, y: 52, width: 6, height: 6, backgroundColor: "#1e1e1e" }),
    textEl("O", 58, 46, { fontSize: 14 }),
  ]),
  makeItem("phy-force-vec", "受力箭头 F", [
    arrowEl([[0, 0], [90, 0]], { strokeColor: "#e03131", strokeWidth: 2 }),
    textEl("F", 38, -26, { strokeColor: "#e03131" }),
  ]),
  makeItem("phy-gravity-vec", "重力箭头 mg", [
    arrowEl([[0, 0], [0, 80]], { strokeColor: "#e03131", strokeWidth: 2 }),
    textEl("mg", 10, 32, { strokeColor: "#e03131" }),
  ]),
  makeItem("phy-axes-xy", "直角坐标系 x-y", [
    arrowEl([[0, 110], [180, 110]]),
    arrowEl([[20, 130], [20, 0]]),
    textEl("x", 172, 114),
    textEl("y", 2, 0),
    textEl("O", 4, 114),
  ]),
  makeItem("phy-axes-vt", "v-t 图像坐标系", [
    arrowEl([[0, 110], [180, 110]]),
    arrowEl([[20, 130], [20, 0]]),
    textEl("t", 172, 114),
    textEl("v", 2, 0),
    textEl("O", 4, 114),
  ]),
  makeItem("phy-cart", "实验小车", [
    baseEl({ type: "rectangle", x: 10, y: 0, width: 72, height: 28, backgroundColor: "#e9ecef" }),
    baseEl({ type: "ellipse", x: 18, y: 24, width: 16, height: 16, backgroundColor: "#ffffff" }),
    baseEl({ type: "ellipse", x: 58, y: 24, width: 16, height: 16, backgroundColor: "#ffffff" }),
  ]),
  makeItem("phy-tape", "打点计时器纸带", [
    baseEl({ type: "rectangle", x: 0, y: 0, width: 180, height: 26 }),
    baseEl({ type: "ellipse", x: 18, y: 10, width: 5, height: 5, backgroundColor: "#1e1e1e" }),
    baseEl({ type: "ellipse", x: 46, y: 10, width: 5, height: 5, backgroundColor: "#1e1e1e" }),
    baseEl({ type: "ellipse", x: 82, y: 10, width: 5, height: 5, backgroundColor: "#1e1e1e" }),
    baseEl({ type: "ellipse", x: 126, y: 10, width: 5, height: 5, backgroundColor: "#1e1e1e" }),
    baseEl({ type: "ellipse", x: 164, y: 10, width: 5, height: 5, backgroundColor: "#1e1e1e" }),
  ]),

  // ========== 二、电学与电路 ==========
  makeItem("phy-battery", "直流电源 (E, r)", [
    lineEl([[0, 24], [32, 24]]),
    lineEl([[32, 4], [32, 44]], { strokeWidth: 2 }),
    lineEl([[44, 14], [44, 34]], { strokeWidth: 4 }),
    lineEl([[44, 24], [76, 24]]),
    textEl("E, r", 22, -22),
  ]),
  makeItem("phy-ac-source", "交流电源 (~)", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("~", 30, 8, { fontSize: 22 }),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-resistor", "定值电阻 R", [
    lineEl([[0, 16], [24, 16]]),
    baseEl({ type: "rectangle", x: 24, y: 4, width: 56, height: 24 }),
    lineEl([[80, 16], [104, 16]]),
    textEl("R", 42, -22),
  ]),
  makeItem("phy-rheostat", "滑动变阻器", [
    lineEl([[0, 28], [22, 28]]),
    baseEl({ type: "rectangle", x: 22, y: 16, width: 60, height: 24 }),
    lineEl([[82, 28], [104, 28]]),
    arrowEl([[52, 0], [52, 16]]),
    lineEl([[52, 0], [104, 0]]),
    textEl("P", 44, -22, { fontSize: 14 }),
  ]),
  makeItem("phy-bulb", "小灯泡", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    lineEl([[25, 7], [55, 37]]),
    lineEl([[55, 7], [25, 37]]),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-switch", "开关 S", [
    lineEl([[0, 20], [26, 20]]),
    baseEl({ type: "ellipse", x: 24, y: 17, width: 6, height: 6 }),
    lineEl([[29, 18], [58, 4]]),
    baseEl({ type: "ellipse", x: 58, y: 17, width: 6, height: 6 }),
    lineEl([[64, 20], [90, 20]]),
    textEl("S", 38, -22, { fontSize: 14 }),
  ]),
  makeItem("phy-ammeter", "电流表 A", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("A", 30, 10),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-voltmeter", "电压表 V", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("V", 30, 10),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-galvanometer", "灵敏电流计 G", [
    lineEl([[0, 22], [18, 22]]),
    baseEl({ type: "ellipse", x: 18, y: 0, width: 44, height: 44 }),
    textEl("G", 30, 10),
    lineEl([[62, 22], [80, 22]]),
  ]),
  makeItem("phy-capacitor", "平行板电容器 C", [
    lineEl([[0, 22], [32, 22]]),
    lineEl([[32, 2], [32, 42]]),
    lineEl([[44, 2], [44, 42]]),
    lineEl([[44, 22], [76, 22]]),
    textEl("C", 30, -22),
  ]),
  makeItem("phy-diode", "二极管", [
    lineEl([[0, 18], [26, 18]]),
    lineEl([[26, 4], [26, 32], [52, 18], [26, 4]]),
    lineEl([[52, 4], [52, 32]]),
    lineEl([[52, 18], [78, 18]]),
  ]),
  makeItem("phy-ground-elec", "接地符号", [
    lineEl([[18, 0], [18, 22]]),
    lineEl([[2, 22], [34, 22]]),
    lineEl([[8, 29], [28, 29]]),
    lineEl([[14, 36], [22, 36]]),
  ]),
  makeItem("phy-transformer", "理想变压器", [
    lineEl([[0, 12], [28, 12], [28, 68], [0, 68]]),
    lineEl([[38, 8], [38, 72]]),
    lineEl([[46, 8], [46, 72]]),
    lineEl([[84, 12], [56, 12], [56, 68], [84, 68]]),
    textEl("n1", 8, 30, { fontSize: 13 }),
    textEl("n2", 62, 30, { fontSize: 13 }),
  ]),

  // ========== 三、磁场与电磁感应 ==========
  makeItem("phy-bfield-in", "匀强磁场（向里 ×）", magneticGrid(4, 3, "×")),
  makeItem("phy-bfield-out", "匀强磁场（向外 ·）", magneticGrid(4, 3, "•")),
  makeItem("phy-wire-in", "通电导线（向里 ⊗）", [
    baseEl({ type: "ellipse", x: 0, y: 0, width: 28, height: 28 }),
    textEl("×", 5, 2, { fontSize: 18 }),
  ]),
  makeItem("phy-wire-out", "通电导线（向外 ⊙）", [
    baseEl({ type: "ellipse", x: 0, y: 0, width: 28, height: 28 }),
    baseEl({ type: "ellipse", x: 11, y: 11, width: 6, height: 6, backgroundColor: "#1e1e1e" }),
  ]),
  makeItem("phy-rails-rod", "平行导轨与导体棒", [
    lineEl([[0, 10], [180, 10]]),
    lineEl([[0, 74], [180, 74]]),
    lineEl([[100, 2], [100, 82]], { strokeWidth: 4, strokeColor: "#1971c2" }),
    arrowEl([[104, 42], [148, 42]], { strokeColor: "#e03131" }),
    textEl("v", 122, 16, { strokeColor: "#e03131" }),
  ]),

  // ========== 四、光学、波动与热学 ==========
  makeItem("phy-convex-lens", "凸透镜与主光轴", [
    lineEl([[0, 60], [220, 60]], { strokeStyle: "dashed", strokeWidth: 1 }),
    arrowEl([[110, 10], [110, 110]], { startArrowhead: "arrow", endArrowhead: "arrow" }),
  ]),
  makeItem("phy-concave-lens", "凹透镜与主光轴", [
    lineEl([[0, 60], [220, 60]], { strokeStyle: "dashed", strokeWidth: 1 }),
    lineEl([[110, 12], [110, 108]]),
    lineEl([[100, 6], [110, 16], [120, 6]]),
    lineEl([[100, 114], [110, 104], [120, 114]]),
  ]),
  makeItem("phy-prism", "三棱镜", [
    lineEl([[0, 96], [110, 96], [55, 0], [0, 96]], { backgroundColor: "#e7f5ff" }),
  ]),
  makeItem("phy-glass-slab", "平行玻璃砖", [
    baseEl({ type: "rectangle", x: 0, y: 0, width: 160, height: 64, backgroundColor: "#e7f5ff" }),
  ]),
  makeItem("phy-sine-wave", "简谐横波", [
    arrowEl([[0, 48], [210, 48]]),
    arrowEl([[12, 92], [12, 4]]),
    lineEl([
      [12, 48], [28, 22], [44, 12], [60, 22], [76, 48],
      [92, 74], [108, 84], [124, 74], [140, 48],
      [156, 22], [172, 12], [188, 22], [204, 48],
    ], { strokeColor: "#1971c2" }),
  ]),
  makeItem("phy-cylinder", "气缸与活塞", [
    lineEl([[0, 0], [0, 90], [140, 90], [140, 0]]),
    baseEl({ type: "rectangle", x: 2, y: 34, width: 136, height: 14, backgroundColor: "#ced4da" }),
    lineEl([[70, 0], [70, 34]], { strokeWidth: 4 }),
  ]),
];
