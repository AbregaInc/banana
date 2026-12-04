import { initWasm, Resvg } from "@resvg/resvg-wasm";

let ready = null;

export function svgRasterizer(load) {
  return async (svg, px) => {
    ready ??= (async () => initWasm(await load()))().catch((error) => { ready = null; throw error; });
    await ready;
    const resvg = new Resvg(svg, { fitTo: { mode: "width", value: px }, font: { loadSystemFonts: false }, background: "rgba(0,0,0,0)" });
    try {
      if (!(resvg.width > 0 && resvg.height > 0) || resvg.height / resvg.width > 2) throw new Error("svg: not a logo's shape");
      const rendered = resvg.render();
      try { return rendered.asPng(); } finally { rendered.free?.(); }
    } finally { resvg.free?.(); }
  };
}

export async function nodeSvgRasterizer() {
  const { readFile } = await import("node:fs/promises");
  const { createRequire } = await import("node:module");
  const path = createRequire(import.meta.url).resolve("@resvg/resvg-wasm/index_bg.wasm");
  return svgRasterizer(() => readFile(path));
}
