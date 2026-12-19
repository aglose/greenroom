import http from "node:http";
import { fileURLToPath } from "node:url";
import { createBigQuerySink } from "./bigquery.mjs";
import { createRateLimiter } from "./ratelimit.mjs";
import { validateReport } from "./validate.mjs";

export const MAX_BODY_BYTES = 8192;

function readJsonBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    let settled = false;

    req.on("data", (chunk) => {
      if (settled) return;
      total += chunk.length;
      if (total > maxBytes) {
        settled = true;
        reject(Object.assign(new Error("payload too large"), { statusCode: 413 }));
        req.resume();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (settled) return;
      settled = true;
      try {
        const text = Buffer.concat(chunks).toString("utf8");
        resolve(JSON.parse(text));
      } catch {
        reject(Object.assign(new Error("invalid json"), { statusCode: 400 }));
      }
    });
    req.on("error", (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    });
  });
}

function sendJson(res, status, body) {
  const data = JSON.stringify(body);
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Cache-Control": "no-store",
    "Content-Length": Buffer.byteLength(data),
  });
  res.end(data);
}

// The caller's address. Cloud Run's front end appends the address it saw to X-Forwarded-For, so only the last
// entry is trustworthy: everything before it is whatever the caller sent, and keying on the first entry let a
// caller pick a new key (and a fresh allowance) with every request. This holds while the app posts straight to
// the service's run.app address: behind a load balancer the last entry would be the balancer's, and every caller
// would share one allowance.
export function clientKey(req) {
  const forwarded = req.headers["x-forwarded-for"];
  if (typeof forwarded === "string") {
    const last = forwarded.split(",").pop().trim();
    if (last.length > 0) return last;
  }
  return req.socket?.remoteAddress || "unknown";
}

export function createReportsServer({
  sink,
  allowRequest = createRateLimiter({
    max: Number(process.env.RATE_LIMIT_MAX || 120),
    windowMs: Number(process.env.RATE_LIMIT_WINDOW_MS || 60_000),
  }),
  // A ceiling on the valid reports one instance writes in a window, whoever sends them: it bounds what many
  // addresses together can put into BigQuery (1,200 a minute with deploy.sh's two instances). It is asked only
  // for a report that passed validation, so junk cannot use it up and lock real reports out.
  allowAny = createRateLimiter({
    max: Number(process.env.RATE_LIMIT_GLOBAL_MAX || 600),
    windowMs: Number(process.env.RATE_LIMIT_WINDOW_MS || 60_000),
  }),
  now = () => new Date(),
  logError = (msg) => console.error(msg),
} = {}) {
  if (typeof sink !== "function") {
    throw new Error("sink function is required");
  }

  return http.createServer(async (req, res) => {
    const url = new URL(req.url || "/", "http://localhost");

    if (url.pathname === "/health" || url.pathname === "/healthz") {
      if (req.method !== "GET" && req.method !== "HEAD") {
        sendJson(res, 405, { error: "method not allowed" });
        return;
      }
      if (req.method === "HEAD") {
        res.writeHead(200, { "Cache-Control": "no-store" });
        res.end();
        return;
      }
      sendJson(res, 200, { ok: true });
      return;
    }

    if (url.pathname !== "/report") {
      sendJson(res, 404, { error: "not found" });
      return;
    }

    if (req.method !== "POST") {
      sendJson(res, 405, { error: "method not allowed" });
      return;
    }

    if (!allowRequest(clientKey(req))) {
      sendJson(res, 429, { error: "too many requests" });
      return;
    }

    const contentType = String(req.headers["content-type"] || "").toLowerCase();
    if (!contentType.startsWith("application/json")) {
      sendJson(res, 415, { error: "content-type must be application/json" });
      return;
    }

    let body;
    try {
      body = await readJsonBody(req, MAX_BODY_BYTES);
    } catch (err) {
      const code = err?.statusCode || 400;
      sendJson(res, code, { error: code === 413 ? "payload too large" : "invalid json" });
      return;
    }

    const result = validateReport(body, now());
    if (!result.ok) {
      sendJson(res, 400, { error: result.error });
      return;
    }

    if (!allowAny("all")) {
      sendJson(res, 429, { error: "too many requests" });
      return;
    }

    try {
      await sink(result.row);
    } catch (err) {
      logError(`report insert failed (kind=${result.row.kind}): ${err?.message || err}`);
      sendJson(res, 503, { error: "temporarily unavailable" });
      return;
    }

    res.writeHead(204, { "Cache-Control": "no-store" });
    res.end();
  });
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const port = Number(process.env.PORT || 8080);
  const sink = createBigQuerySink({
    projectId: process.env.BQ_PROJECT,
    datasetId: process.env.BQ_DATASET || "greenroom_reports",
    tableId: process.env.BQ_TABLE || "reports",
  });
  const server = createReportsServer({ sink });
  server.listen(port, () => {
    console.log(`greenroom-reports listening on :${port}`);
  });
}
