import assert from "node:assert/strict";
import { apply, __test } from "./index.js";

// 回归：同一次热键广播应等所有订阅页面都报到（截图请求或 decline）后再仲裁。
// 旧实现固定 80ms 落锤，聚焦页稍慢（例如 110ms）到达就会被先到的后台页抢走。
const routes = new Map();
apply({
	logger: () => ({ info: () => {}, warn: () => {} }),
	webServer: {
		register(route) {
			routes.set(route.path, route);
		},
	},
});

const capture = routes.get("/api/dsh-print-screen/capture");
const events = routes.get("/api/dsh-print-screen/events");
assert.ok(capture && events, "capture and events routes registered");

function callHandler(route, { body, method = "POST", headers = {} } = {}) {
	const chunks = [];
	const state = { status: 0, headers: {}, chunks };
	const req = Object.assign(
		(async function* () {
			if (body !== undefined) yield Buffer.from(JSON.stringify(body));
		})(),
		{
			method,
			headers: { "content-type": "application/json", host: "127.0.0.1:7395", ...headers },
			on() {
				return this;
			},
		},
	);
	const res = {
		writableEnded: false,
		destroyed: false,
		writeHead(code, h) {
			state.status = code;
			state.headers = h ?? {};
		},
		write(chunk) {
			if (chunk) chunks.push(Buffer.from(chunk));
			return true;
		},
		on() {
			return this;
		},
		end(chunk) {
			this.writableEnded = true;
			if (chunk) chunks.push(Buffer.from(chunk));
		},
	};
	return { req, res, state, run: () => route.handler(req, res) };
}

function subscribe() {
	const stream = callHandler(events, { method: "GET" });
	stream.run();
	assert.equal(stream.state.status, 200, "SSE subscriber should connect");
	return stream;
}
const subscribers = [subscribe(), subscribe(), subscribe()];

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const hotkeyId = __test.broadcastHotkey();
assert.equal(typeof hotkeyId, "string", "broadcast returns the event id");
for (const subscriber of subscribers) {
	const sse = Buffer.concat(subscriber.state.chunks).toString("utf8");
	assert.ok(sse.includes(hotkeyId), "each SSE subscriber receives the broadcast id");
}

const makeShot = (extra) =>
	callHandler(capture, {
		body: { hide: false, delayMs: 0, selfTest: true, hotkeyId, ...extra },
	});

// 3 个订阅页：一个没有 composer 立即 decline，一个未聚焦页先到，聚焦页 110ms 后才到。
const decline = makeShot({ hotkeyDecline: true });
const declineRun = decline.run();
await sleep(10);
const unfocused = makeShot({ hotkeyFocused: false, hotkeyLastFocusAt: 1000, hotkeyVisible: true });
const unfocusedRun = unfocused.run();
await sleep(100);
const focused = makeShot({ hotkeyFocused: true, hotkeyLastFocusAt: 100, hotkeyVisible: true });
const focusedRun = focused.run();
await Promise.all([declineRun, unfocusedRun, focusedRun]);

assert.equal(focused.state.status, 200, "focused page must win even when it arrives after the old 80ms window");
assert.equal(unfocused.state.status, 204, "earlier unfocused page must lose");
assert.equal(decline.state.status, 204, "declining page must not capture");
console.log("ok — hotkey barrier waits for all broadcast pages; a focused page 110ms late still wins");
process.exit(0);
