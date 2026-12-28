import assert from "node:assert/strict";
import { apply } from "./index.js";

/**
 * 模拟 Cordis 的 effect 语义：execute 立即执行并收集 disposer，插件卸载时逆序执行。
 * webServer.register 与 DSH 一样返回 disposer，且重复 path 直接抛错。
 */
function makeContext({ appReady } = {}) {
	const routes = new Map();
	const effects = [];
	const ctx = {
		logger: () => ({ info: () => {}, warn: () => {} }),
		get(name) {
			if (name === "appReady") return appReady;
			return undefined;
		},
		effect(execute, label) {
			const dispose = execute();
			assert.equal(typeof dispose, "function", `effect ${label} must return a disposer`);
			effects.push({ label, dispose });
			return dispose;
		},
		webServer: {
			register(route) {
				if (routes.has(route.path)) {
					throw new Error(`webserver: duplicate ${route.kind} route "${route.path}"`);
				}
				routes.set(route.path, route);
				return () => {
					routes.delete(route.path);
				};
			},
		},
	};
	return { ctx, routes, effects };
}

async function unload(context) {
	for (const effect of [...context.effects].reverse()) await effect.dispose();
	context.effects.length = 0;
}

async function callHealth(route) {
	const state = { status: 0, chunks: [] };
	const req = Object.assign(
		(async function* () {})(),
		{ method: "GET", headers: { host: "127.0.0.1:1234" }, on() { return this; } },
	);
	const res = {
		writableEnded: false,
		destroyed: false,
		writeHead(code) { state.status = code; },
		write(chunk) { if (chunk) state.chunks.push(Buffer.from(chunk)); return true; },
		on() { return this; },
		end(chunk) { this.writableEnded = true; if (chunk) state.chunks.push(Buffer.from(chunk)); },
	};
	await route.handler(req, res);
	return JSON.parse(Buffer.concat(state.chunks).toString("utf8"));
}

async function selfTestCapture(route, extra = {}) {
	const state = { status: 0, headers: {}, chunks: [] };
	const req = Object.assign(
		(async function* () {
			yield Buffer.from(JSON.stringify({ hide: false, delayMs: 0, selfTest: true, ...extra }));
		})(),
		{ method: "POST", headers: { "content-type": "application/json", host: "127.0.0.1:1234" }, on() { return this; } },
	);
	const res = {
		writableEnded: false,
		destroyed: false,
		writeHead(code, headers) { state.status = code; state.headers = headers ?? {}; },
		write(chunk) { if (chunk) state.chunks.push(Buffer.from(chunk)); return true; },
		on() { return this; },
		end(chunk) { this.writableEnded = true; if (chunk) state.chunks.push(Buffer.from(chunk)); },
	};
	await route.handler(req, res);
	return state;
}

const EXPECTED_ROUTES = [
	"/api/dsh-print-screen/capture",
	"/api/dsh-print-screen/events",
	"/api/dsh-print-screen/health",
	"/api/dsh-print-screen/record",
];

// 第一次加载：四个路由都登记到 effect，且所有 effect 都有 disposer。
const first = makeContext();
apply(first.ctx);
assert.deepEqual([...first.routes.keys()].sort(), EXPECTED_ROUTES);
assert.ok(first.effects.some((effect) => effect.label === "dsh-print-screen warm-up"));
assert.ok(first.effects.some((effect) => effect.label === "dsh-print-screen helper"));
assert.ok(first.effects.some((effect) => effect.label === "dsh-print-screen hotkey"));
assert.equal(first.effects.filter((effect) => effect.label.endsWith(" route")).length, 4);

const health1 = first.routes.get("/api/dsh-print-screen/health");
let helperSpawned = false;
if (process.platform === "win32") {
	const capture = first.routes.get("/api/dsh-print-screen/capture");
	const shot = await selfTestCapture(capture);
	if (shot.status === 200) {
		helperSpawned = (await callHealth(health1)).helperAlive === true;
	} else {
		const text = Buffer.concat(shot.chunks).toString("utf8");
		if (!text.includes("EPERM") && !text.includes("spawn")) {
			assert.fail(`self-test capture failed: HTTP ${shot.status} ${text}`);
		}
	}
}

// 模拟热重载卸载：路由必须全部移除；helper 必须随插件 effect 停掉。
await unload(first);
assert.deepEqual([...first.routes.keys()], [], "all routes must be disposed on unload");
assert.equal((await callHealth(health1)).helperAlive, false, "helper must be stopped on unload");

// 第二次加载：如果旧路由没清理，这里会因 duplicate exact route 直接抛错。
const second = makeContext();
apply(second.ctx);
assert.deepEqual([...second.routes.keys()].sort(), EXPECTED_ROUTES, "re-apply must succeed without duplicate routes");

// 立刻卸载第二次加载的插件：预热定时器必须被取消，2.5 秒后不能自己拉起助手。
const health2 = second.routes.get("/api/dsh-print-screen/health");
const warmupEffect = second.effects.find((effect) => effect.label === "dsh-print-screen warm-up");
assert.ok(warmupEffect, "warm-up timer must be owned by an effect");
await unload(second);
assert.deepEqual([...second.routes.keys()], []);
await new Promise((resolve) => setTimeout(resolve, 2700));
assert.equal((await callHealth(health2)).helperAlive, false, "a disposed plugin must not spawn a helper later");

// 卸载发生在截图进行中：旧请求必须失败，不能重试；之后旧路由也不能再拉起 helper。
if (process.platform === "win32") {
	const late = makeContext();
	apply(late.ctx);
	const lateCapture = late.routes.get("/api/dsh-print-screen/capture");
	const lateHealth = late.routes.get("/api/dsh-print-screen/health");
	const pending = selfTestCapture(lateCapture, { delayMs: 1500 });
	await new Promise((resolve) => setTimeout(resolve, 2600));
	await unload(late);
	const shot = await pending;
	assert.equal(shot.status, 500, "an in-flight capture must fail when the plugin unloads");
	await new Promise((resolve) => setTimeout(resolve, 1800));
	assert.equal((await callHealth(lateHealth)).helperAlive, false, "unload must not leave a helper behind");

	const afterUnload = await selfTestCapture(lateCapture);
	assert.equal(afterUnload.status, 500, "a disposed instance must refuse new captures");
	assert.equal((await callHealth(lateHealth)).helperAlive, false, "a disposed instance must not spawn a helper");
}

// 有 appReady 时，预热必须等 DSH 就绪才开始，不能在会话加载高峰期抢先拉起 PowerShell。
if (process.platform === "win32") {
	let readyCallback;
	let readyCleaned = false;
	const deferred = makeContext({
		appReady: {
			onReady(callback) {
				readyCallback = callback;
				return () => { readyCleaned = true; };
			},
		},
	});
	apply(deferred.ctx);
	const deferredHealth = deferred.routes.get("/api/dsh-print-screen/health");
	await new Promise((resolve) => setTimeout(resolve, 2700));
	assert.equal((await callHealth(deferredHealth)).helperAlive, false, "warm-up must wait for appReady before spawning the helper");
	assert.equal(typeof readyCallback, "function", "appReady.onReady must be subscribed");
	readyCallback();
	await new Promise((resolve) => setTimeout(resolve, 2700));
	if (helperSpawned) assert.equal((await callHealth(deferredHealth)).helperAlive, true, "warm-up should start after appReady");
	await unload(deferred);
	assert.equal(readyCleaned, true, "the appReady subscription must be disposed on unload");
	assert.equal((await callHealth(deferredHealth)).helperAlive, false, "helper must stop when the deferred warm-up instance unloads");
}

console.log(
	`ok — routes and helper are disposed on unload; re-apply succeeds${helperSpawned ? "" : " (helper spawn skipped or unavailable)"}`,
);
process.exit(0);
