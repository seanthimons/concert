// Run from the project root. Only the synthetic checkpoint reader starts a server.
const { chromium } = require("playwright");
const { spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { writeFileSync } = require("node:fs");
const { once } = require("node:events");

async function measure(checkpoints, rows, out, backend = "ordinary") {
  if (!checkpoints || !/^\d+$/.test(rows) || !out) throw Error("Expected checkpoints, row count and output path");
  if (!["ordinary", "project"].includes(backend)) throw Error("Unknown review backend");
  const server = spawn("Rscript", ["--vanilla", "scripts/session-benchmark/review.R", checkpoints, rows, backend],
    { stdio: ["ignore", "inherit", "pipe"] });
  const lines = createInterface({ input: server.stderr });
  let browser;
  try {
    let url;
    for await (const line of lines) {
      const listener = line.match(/^Listening on (http:\/\/127\.0\.0\.1:\d+)$/);
      if (listener) {
        url = listener[1];
        break;
      }
      console.error(line);
    }
    if (!url) throw Error("Review server failed to start");
    browser = await chromium.launch();
    const runs = [];
    for (let i = 0; i < 3; ++i) {
      const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
      await page.goto(url, { waitUntil: "domcontentloaded", timeout: 300000 });
      await page.waitForFunction(() => window.sessionBenchmark?.results.first, null, { timeout: 300000 });
      const result = await page.evaluate(() => window.sessionBenchmark.pages());
      if (result.first.rows !== 25 || result.pages.length !== 5 || result.pages.some(x => x.rows !== 25)) {
        throw Error("Review page failed to render");
      }
      runs.push(result);
      console.log(rows, i + 1, result.delivery_ms, result.first.frame_ms);
      await page.close();
    }
    writeFileSync(out, JSON.stringify({ version: browser.version(), rows: Number(rows), backend, runs }) + "\n", { flag: "wx" });
  } finally {
    if (browser) await browser.close();
    if (server.exitCode === null && server.signalCode === null) {
      const stopped = once(server, "exit");
      server.kill();
      await stopped;
    }
  }
}

measure(...process.argv.slice(2)).catch(error => {
  console.error(error);
  process.exitCode = 1;
});
