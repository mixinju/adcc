import http from "node:http";
import https from "node:https";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const TARGET = "https://newapi.sankuai.com";
const PORT = 8899;
const LOG_DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), "proxy_logs");

if (!fs.existsSync(LOG_DIR)) fs.mkdirSync(LOG_DIR, { recursive: true });

let reqCount = 0;

const server = http.createServer((req, res) => {
  const chunks = [];

  req.on("data", (chunk) => chunks.push(chunk));
  req.on("end", () => {
    const body = Buffer.concat(chunks);
    const id = ++reqCount;
    const timestamp = new Date().toISOString().replace(/[:.]/g, "-");

    // Print request info
    console.log(`\n[#${id}] ${req.method} ${req.url}`);
    console.log(`  Headers: ${JSON.stringify(req.headers, null, 2)}`);

    // Parse and log body
    let parsedBody = null;
    if (body.length > 0) {
      try {
        parsedBody = JSON.parse(body.toString());
      } catch {
        parsedBody = body.toString();
      }
      console.log(`  Body: ${JSON.stringify(parsedBody, null, 2)}`);
    }

    // Write to JSON file
    const logEntry = {
      id,
      timestamp: new Date().toISOString(),
      method: req.method,
      url: req.url,
      headers: req.headers,
      body: parsedBody,
    };
    const logFile = path.join(LOG_DIR, `${timestamp}_${id}.json`);
    fs.writeFileSync(logFile, JSON.stringify(logEntry, null, 2));
    console.log(`  Saved to: ${logFile}`);

    // Forward to target
    const targetUrl = new URL(req.url, TARGET);
    const options = {
      hostname: targetUrl.hostname,
      port: 443,
      path: targetUrl.pathname + targetUrl.search,
      method: req.method,
      headers: {
        ...req.headers,
        host: targetUrl.hostname,
      },
    };

    const proxyReq = https.request(options, (proxyRes) => {
      const resChunks = [];
      res.writeHead(proxyRes.statusCode, proxyRes.headers);

      proxyRes.on("data", (chunk) => {
        resChunks.push(chunk);
        res.write(chunk);
      });

      proxyRes.on("end", () => {
        res.end();
        const resBody = Buffer.concat(resChunks).toString();
        console.log(`\n[#${id}] Response: ${proxyRes.statusCode}`);
        console.log(`  Response Headers: ${JSON.stringify(proxyRes.headers, null, 2)}`);
        try {
          const parsed = JSON.parse(resBody);
          console.log(`  Response Body: ${JSON.stringify(parsed, null, 2)}`);
        } catch {
          console.log(`  Response Body: ${resBody.slice(0, 2000)}`);
        }

        // Save response to log file
        const resLogFile = path.join(LOG_DIR, `${timestamp}_${id}_response.json`);
        fs.writeFileSync(resLogFile, JSON.stringify({
          id,
          statusCode: proxyRes.statusCode,
          headers: proxyRes.headers,
          body: resBody,
        }, null, 2));
        console.log(`  Response saved to: ${resLogFile}`);
      });
    });

    proxyReq.on("error", (err) => {
      console.error(`  Proxy error: ${err.message}`);
      res.writeHead(502);
      res.end(`Proxy error: ${err.message}`);
    });

    if (body.length > 0) proxyReq.write(body);
    proxyReq.end();
  });
});

server.listen(PORT, () => {
  console.log(`Proxy running on http://localhost:${PORT}`);
  console.log(`Forwarding to: ${TARGET}`);
  console.log(`Logs saved to: ${LOG_DIR}`);
});
