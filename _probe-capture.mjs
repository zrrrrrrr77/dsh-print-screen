import { apply } from "./index.js";

const routes = new Map();
const ctx = {
	logger: () => ({ info: () => {}, warn: (m) => console.log("[warn]", m) }),
	webServer: { register(r) { routes.set(r.path, r); } },
};
apply(ctx);

const capture = routes.get("/api/dsh-print-screen/capture");
const req = Object.assign(
	(async function* () {
		yield Buffer.from(JSON.stringify({ hide: false, delayMs: 0, selfTest: true }));
	})(),
	{ method: "POST", headers: { "content-type": "application/json", host: "127.0.0.1:1" } },
);
let status = 0;
let headers = {};
const chunks = [];
const res = {
	writableEnded: false,
	destroyed: false,
	writeHead(code, h) { status = code; headers = h ?? {}; },
	end(chunk) { this.writableEnded = true; if (chunk) chunks.push(chunk); },
};
await capture.handler(req, res);
console.log("status", status);
console.log("headers", JSON.stringify(headers));
const body = Buffer.concat(chunks);
console.log("bytes", body.length, body.length < 600 ? body.toString("utf8") : "(png)");
process.exit(0);
