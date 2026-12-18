import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { Excalidraw, exportToBlob } from "@excalidraw/excalidraw";
import { PHYSICS_LIBRARY_ITEMS } from "./physics-library.js";

function postHost(payload) {
  try {
    window.webkit?.messageHandlers?.drawingBoard?.postMessage(payload);
  } catch (err) {
    console.error("postHost failed:", err);
  }
}

function blobToBase64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onloadend = () => {
      const result = String(reader.result || "");
      const idx = result.indexOf(",");
      resolve(idx >= 0 ? result.slice(idx + 1) : result);
    };
    reader.onerror = reject;
    reader.readAsDataURL(blob);
  });
}

function App() {
  const apiRef = useRef(null);
  const [theme, setTheme] = useState("light");

  useEffect(() => {
    const onKeyDown = (e) => {
      if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
        e.preventDefault();
        window.ATeachingDrawingBoard?.requestFinish?.();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  useEffect(() => {
    window.ATeachingDrawingBoard = {
      setTheme(nextTheme) {
        setTheme(nextTheme === "dark" ? "dark" : "light");
      },
      clearCanvas() {
        const api = apiRef.current;
        if (!api) return;
        api.resetScene();
      },
      loadScene(sceneJson) {
        const api = apiRef.current;
        if (!api || !sceneJson) return false;
        try {
          const parsed = typeof sceneJson === "string" ? JSON.parse(sceneJson) : sceneJson;
          api.updateScene({
            elements: Array.isArray(parsed.elements) ? parsed.elements : [],
            appState: parsed.appState || {},
          });
          return true;
        } catch (err) {
          console.error("loadScene failed:", err);
          return false;
        }
      },
      async exportDiagram() {
        const api = apiRef.current;
        if (!api) {
          return { ok: false, error: "画板尚未就绪" };
        }
        const elements = api.getSceneElements().filter((el) => !el.isDeleted);
        if (!elements.length) {
          return { ok: false, empty: true, error: "画布为空" };
        }
        const appState = api.getAppState();
        const files = api.getFiles();
        const bgColor = appState.viewBackgroundColor;
        const isTransparent = !bgColor || bgColor === "transparent" || appState.exportBackground === false;
        const blob = await exportToBlob({
          elements,
          appState: {
            ...appState,
            exportBackground: !isTransparent,
            viewBackgroundColor: isTransparent ? "transparent" : bgColor,
            exportScale: 2,
          },
          files,
          mimeType: "image/png",
          exportPadding: 16,
        });
        const pngBase64 = await blobToBase64(blob);
        const scene = JSON.stringify({
          type: "excalidraw",
          version: 2,
          source: "ATeaching",
          elements,
          appState: {
            viewBackgroundColor: isTransparent ? "transparent" : bgColor,
            exportBackground: !isTransparent,
            gridSize: appState.gridSize ?? null,
          },
        });
        return { ok: true, pngBase64, scene };
      },
      async requestFinish() {
        const res = await window.ATeachingDrawingBoard.exportDiagram();
        postHost({ type: "exportResult", ...res });
      },
    };
    postHost({ type: "ready", engine: "excalidraw" });
  }, []);

  return (
    <div style={{ width: "100vw", height: "100vh", overflow: "hidden" }}>
      <Excalidraw
        excalidrawAPI={(api) => {
          apiRef.current = api;
        }}
        langCode="zh-CN"
        theme={theme}
        initialData={{
          appState: {
            viewBackgroundColor: "#ffffff",
            currentItemRoughness: 0,
            currentItemStrokeWidth: 2,
            activeTool: { type: "freedraw" },
          },
          libraryItems: PHYSICS_LIBRARY_ITEMS,
        }}
        UIOptions={{
          canvasActions: {
            loadScene: true,
            saveToActiveFile: false,
            export: { saveFileToDisk: true },
            toggleTheme: true,
          },
        }}
      />
    </div>
  );
}

const rootEl = document.getElementById("root");
createRoot(rootEl).render(<App />);
