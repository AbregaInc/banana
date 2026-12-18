#!/usr/bin/env node
import { chromium } from "playwright-core";
import { tmpdir } from "node:os";
import { createServer } from "node:http";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { extname, join, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as delay } from "node:timers/promises";

const site = fileURLToPath(new URL("./site", import.meta.url));
const type = {
  ".html": "text/html",
  ".css": "text/css",
  ".js": "text/javascript",
  ".png": "image/png",
  ".webp": "image/webp",
  ".woff2": "font/woff2",
  ".svg": "image/svg+xml",
};
const server = createServer((request, response) => {
  try {
    const path = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
    const file = resolve(site, "." + (path === "/" ? "/index.html" : path));
    if (!file.startsWith(site + sep)) throw new Error("Outside the site");
    const body = readFileSync(file);
    response.writeHead(200, {"Content-Type": type[extname(file)] ?? "application/octet-stream"});
    response.end(body);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));

const frames = mkdtempSync(join(tmpdir(), "banana-email-preview-"));
let browser;
try {
  browser = await chromium.launch({
    channel: process.env.BANANA_CHROMIUM_CHANNEL || "chromium-headless-shell",
  });
  const page = await browser.newPage({
    viewport: {width: 1200, height: 630},
    deviceScaleFactor: 1,
    reducedMotion: "reduce",
  });
  await page.goto(`http://127.0.0.1:${server.address().port}`, {waitUntil: "networkidle"});
  await page.addStyleTag({content: `
    body { overflow: hidden; }
    header { padding-block: 12px; }
    header nav, header .btn, .skip, .intro .download-actions, .intro .compatibility, .intro .beta-link,
    .playback-bar button, .features, .home-faq, .home-download, body > footer { display: none !important; }
    .intro { padding: 14px 25px 19px; }
    h1 { font-size: 59px; }
    .intro p { font-size: 15px; margin-top: 6px; }
    .stage-shell { padding-block: 16px 21px; }
    .scene { --pane-inset: 13px; }
    .thread { padding-inline: 16px; }
    .playback-bar { margin-top: 9px; }
  `});
  await page.evaluate(() => document.fonts.ready);
  await page.screenshot({path: join(site, "assets/img/social-email-calendar.png")});
  if (!process.argv.includes("--image-only")) {
    await page.emulateMedia({reducedMotion: "no-preference"});
    await page.locator("#playback").evaluate(button => button.click());
    const scene = page.locator(".scene");
    const timeline = [];
    const started = performance.now();
    const frameInterval = 1000 / 24;
    let settledAt;
    while (settledAt === undefined || performance.now() - settledAt < 1400) {
      const frameStart = performance.now();
      if (frameStart - started > 20000) throw new Error("The homepage animation did not finish");
      const file = `f${String(timeline.length).padStart(4, "0")}.png`;
      await page.screenshot({path: join(frames, file)});
      timeline.push({file, time: frameStart});
      if (settledAt === undefined && await scene.getAttribute("data-stage") === "synced") {
        settledAt = frameStart;
      }
      await delay(Math.max(0, frameInterval - (performance.now() - frameStart)));
    }
    const end = performance.now();
    const list = timeline.map(({file, time}, index) => {
      const duration = ((timeline[index + 1]?.time ?? end) - time) / 1000;
      return `file '${file}'\nduration ${duration}`;
    });
    list.push(`file '${timeline.at(-1).file}'`);
    const manifest = join(frames, "frames.txt");
    writeFileSync(manifest, list.join("\n") + "\n");
    execFileSync("ffmpeg", [
      "-loglevel", "error", "-y", "-f", "concat", "-safe", "0", "-i", manifest,
      "-vf", "fps=24", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20",
      "-movflags", "+faststart", "-an", join(site, "assets/video/social-email-calendar.mp4"),
    ], {stdio: "inherit"});
  }
} finally {
  await browser?.close();
  server.close();
  rmSync(frames, {recursive: true, force: true});
}
