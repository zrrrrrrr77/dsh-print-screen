import assert from "node:assert/strict";
import { apply, name, inject, parseHelperReply } from "./index.js";
import { mkdtemp, mkdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

const routes = new Map();
const ledgerDir = await mkdtemp(join(tmpdir(), "dsh-shot-ledger-"));
const fakeSession = { id: "test-session" };
// 默认一直返回会话/账本目录；竞态测试临时让 sessions.get 或 workingDirectory.get 改变返回值。
let sessionResolveBudget = Infinity;
let workingDirectorySequence = null;

const ctx = {
	logger: () => ({ info: () => {}, warn: () => {} }),
	get(service) {
		if (service === "sessions") {
			return {
				get: (id) => {
					if (id !== "test-session") return undefined;
					if (Number.isFinite(sessionResolveBudget)) {
						if (sessionResolveBudget <= 0) return undefined;
						sessionResolveBudget -= 1;
					}
					return fakeSession;
				},
			};
		}
		if (service === "workingDirectory") {
			return {
				get: (session) => {
					if (session !== fakeSession) return undefined;
					if (Array.isArray(workingDirectorySequence) && workingDirectorySequence.length > 0) {
						return workingDirectorySequence.length > 1 ? workingDirectorySequence.shift() : workingDirectorySequence[0];
					}
					return ledgerDir;
				},
			};
		}
		return undefined;
	},
	webServer: {
		register(route) {
			routes.set(route.path, route);
		},
	},
};

assert.equal(name, "dsh-print-screen");
assert.deepEqual(inject, ["webServer"]);

// 5A：helper 协议解析——成功/取消带匹配计数，错误消息仍是 base64 UTF-8
assert.deepEqual(parseHelperReply("7|ok|0"), { id: "7", status: "ok", message: undefined, matched: 0, hideFailed: undefined });
assert.deepEqual(parseHelperReply("8|ok|2|0"), { id: "8", status: "ok", message: undefined, matched: 2, hideFailed: 0 });
assert.deepEqual(parseHelperReply("9|ok|"), { id: "9", status: "ok", message: undefined, matched: undefined, hideFailed: undefined });
assert.deepEqual(parseHelperReply("12|ok|2|1"), { id: "12", status: "ok", message: undefined, matched: 2, hideFailed: 1 });
assert.equal(parseHelperReply("10|cancel|1").matched, 1);
assert.equal(parseHelperReply("11|error|" + Buffer.from("boom", "utf8").toString("base64")).message, "boom");
assert.equal(parseHelperReply("no-separator"), undefined);
console.log("ok — helper reply protocol (matched count + error message)");

apply(ctx);

const health = routes.get("/api/dsh-print-screen/health");
const capture = routes.get("/api/dsh-print-screen/capture");
const record = routes.get("/api/dsh-print-screen/record");
const events = routes.get("/api/dsh-print-screen/events");
assert.ok(health && capture && record, "routes registered");

// 回归测试：所有 .ps1 必须是 UTF-8 带 BOM。
// PowerShell 5.1 对没有 BOM 的脚本按系统 ANSI 代码页解码，冻结画面上的中文提示会变成乱码。
{
	const { readFileSync } = await import("node:fs");
	for (const file of ["helper.ps1", "test-hide.ps1", "test-helper.ps1", "test-drag.ps1", "test-target.ps1", "test-window.ps1"]) {
		const bytes = readFileSync(new URL(`./${file}`, import.meta.url));
		assert.ok(
			bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf,
			`${file} 缺少 UTF-8 BOM：PowerShell 5.1 会把中文按 GBK 解码`,
		);
	}
	console.log("ok — every .ps1 is UTF-8 with BOM");
}

// 全局热键的推送通道：SSE 长连接 + 跨站/方法拒绝
{
	assert.ok(events, "/events 路由要注册（全局热键靠它推送）");
	const stream = callHandler(events, { method: "GET" });
	stream.run();
	assert.equal(stream.state.status, 200, "GET /events 应该是 200");
	assert.match(String(stream.state.headers["Content-Type"]), /^text\/event-stream/, "应该是 SSE");
	assert.match(Buffer.concat(stream.state.chunks).toString("utf8"), /retry:/, "应先发一条 retry");

	const cross = callHandler(events, { method: "GET", headers: { origin: "http://evil.example" } });
	cross.run();
	assert.equal(cross.state.status, 403, "跨站 GET 要被拒");

	const wrongMethod = callHandler(events, { method: "POST" });
	wrongMethod.run();
	assert.equal(wrongMethod.state.status, 405, "/events 只收 GET");
	console.log("ok — hotkey SSE route (stream + cross-origin + method)");
}

/** 造一个假的 req/res，跑一次 handler。传路由对象或函数都行。 */
function callHandler(route, { body, method = "POST", headers = {} } = {}) {
	const handler = typeof route === "function" ? route : route.handler;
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
			if (chunk) chunks.push(chunk);
		},
	};
	return { req, res, state, run: () => handler(req, res) };
}

/** 沙箱里 spawn powershell 会被拒（EPERM），这时跳过依赖真实截图的断言。 */
function captureBlocked(state) {
	if (state.status !== 500) return false;
	const text = Buffer.concat(state.chunks).toString("utf8");
	return text.includes("EPERM") || text.includes("spawn");
}

async function readLedger() {
	try {
		return JSON.parse(await readFile(join(ledgerDir, "screenshots.json"), "utf8"));
	} catch {
		return [];
	}
}

// health
{
	const { state, run } = callHandler(health, { method: "GET", body: undefined });
	run();
	assert.equal(state.status, 200);
	assert.equal(JSON.parse(Buffer.concat(state.chunks).toString()).ok, true);
}

// capture：selfTest 跳过全屏拉框窗口，只截一块固定区域
let captureWorks = false;
{
	const { state, run } = callHandler(capture, { body: { hide: false, delayMs: 0, selfTest: true } });
	await run();
	if (captureBlocked(state)) {
		console.log("skip — capture needs to spawn powershell.exe, which this sandbox blocks");
	} else {
		assert.equal(state.status, 200, `capture status ${state.status}`);
		assert.equal(state.headers["Content-Type"], "image/png");
		const buffer = Buffer.concat(state.chunks);
		assert.equal(Number(state.headers["Content-Length"]), buffer.length);
		assert.equal(buffer.subarray(0, 8).toString("hex"), "89504e470d0a1a0a");
		assert.equal(buffer.readUInt32BE(16), 320, "unexpected width");
		assert.equal(buffer.readUInt32BE(20), 200, "unexpected height");
		assert.match(state.headers["X-Screenshot-Sha256"], /^[0-9a-f]{64}$/u, "sha256 header missing");
		captureWorks = true;
		console.log(`ok — self-test crop 320x200, ${buffer.length} bytes`);
	}
}

// capture 不再自己写账本：截完就该是空的
{
	assert.deepEqual(await readLedger(), [], "capture must not write the ledger any more");
	console.log("ok — capture no longer writes the ledger");
}

// 另存到会话目录：带 saveDir + fileName 时，除了返回图片还要落盘一份
if (captureWorks) {
	const dir = await mkdtemp(join(tmpdir(), "dsh-shot-save-"));
	const fileName = "screenshot-2026-10-26_22-45-00.png";
	const shot = async (extra) =>
		callHandler(capture, { body: { hide: false, delayMs: 0, selfTest: true, saveDir: dir, fileName, ...extra } });

	const first = await shot({});
	await first.run();
	assert.equal(first.state.status, 200);
	const savedPath = decodeURIComponent(first.state.headers["X-Screenshot-Saved"]);
	assert.equal(savedPath, join(dir, fileName));
	const savedBytes = await readFile(savedPath);
	assert.equal(savedBytes.subarray(0, 8).toString("hex"), "89504e470d0a1a0a");

	// 同一秒再来一张：不覆盖，自动加 -1
	const second = await shot({});
	await second.run();
	assert.equal(decodeURIComponent(second.state.headers["X-Screenshot-Saved"]), join(dir, fileName.replace(/\.png$/u, "-1.png")));

	// 目录不存在：静默跳过，不影响返回图片
	const missing = await shot({ saveDir: join(dir, "nope") });
	await missing.run();
	assert.equal(missing.state.status, 200);
	assert.equal(missing.state.headers["X-Screenshot-Saved"], undefined);

	// 怪名字：以点开头 / 带 .. 都拒绝，不落盘也不报错
	for (const bad of ["..png", ".hidden.png", "..\\evil.png"]) {
		const rejected = await shot({ fileName: bad });
		await rejected.run();
		assert.equal(rejected.state.status, 200);
		assert.equal(rejected.state.headers["X-Screenshot-Saved"], undefined, `should reject ${bad}`);
	}

	await rm(dir, { recursive: true, force: true });
	console.log("ok — screenshot also saved into the session folder");
} else {
	console.log("skip — session-folder copy tests need a working capture");
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// 同一次热键广播：多个页面带同一个 eventId 请求，宿主短暂仲裁选出最可能是当前页的那个；
// 落选页面和延迟到达的重复请求都静默返回 204，不同事件仍由截图互斥得到 200/409。
if (captureWorks) {
	const duplicateId = "10000000-0000-4000-8000-000000000001";
	const makeHotkeyShot = (hotkeyId, priority = {}) =>
		callHandler(capture, { body: { hide: false, delayMs: 0, selfTest: true, hotkeyId, ...priority } });
	const first = makeHotkeyShot(duplicateId);
	const duplicate = makeHotkeyShot(duplicateId);
	await Promise.all([first.run(), duplicate.run()]);
	assert.deepEqual([first.state.status, duplicate.state.status].sort((a, b) => a - b), [200, 204]);
	const delayed = makeHotkeyShot(duplicateId);
	await delayed.run();
	assert.equal(delayed.state.status, 204, "delayed duplicate hotkey request must stay claimed");

	// 不同事件或手动点击没有共享 eventId，但宿主互斥仍只允许一个截图执行。
	const left = makeHotkeyShot("10000000-0000-4000-8000-000000000002");
	const right = makeHotkeyShot("10000000-0000-4000-8000-000000000003");
	await Promise.all([left.run(), right.run()]);
	assert.deepEqual([left.state.status, right.state.status].sort((a, b) => a - b), [200, 409]);
	console.log("ok — hotkey eventId dedupe, delayed duplicates and host-wide capture mutex");

	// 焦点优先：先到的后台页（未聚焦）不能抢走后到的聚焦页。
	const focusId = "10000000-0000-4000-8000-000000000004";
	const unfocused = makeHotkeyShot(focusId, { hotkeyFocused: false, hotkeyLastFocusAt: 900, hotkeyVisible: true });
	const unfocusedRun = unfocused.run();
	await sleep(15);
	const focused = makeHotkeyShot(focusId, { hotkeyFocused: true, hotkeyLastFocusAt: 100, hotkeyVisible: true });
	await Promise.all([unfocusedRun, focused.run()]);
	assert.equal(focused.state.status, 200, "focused page must win over an earlier unfocused page");
	assert.equal(unfocused.state.status, 204, "unfocused page must be silently ignored");
	console.log("ok — hotkey arbitration: focused page beats an earlier background page");

	// 最近激活优先：都未聚焦时，最近激活时间大的页面赢，即使它后到。
	const recentId = "10000000-0000-4000-8000-000000000005";
	const stale = makeHotkeyShot(recentId, { hotkeyFocused: false, hotkeyLastFocusAt: 1000, hotkeyVisible: true });
	const staleRun = stale.run();
	await sleep(15);
	const recent = makeHotkeyShot(recentId, { hotkeyFocused: false, hotkeyLastFocusAt: 2000, hotkeyVisible: true });
	await Promise.all([staleRun, recent.run()]);
	assert.equal(recent.state.status, 200, "more recently active page must win");
	assert.equal(stale.state.status, 204, "stale page must be silently ignored");
	console.log("ok — hotkey arbitration: most recently active page wins");

	// 都未聚焦且没有激活记录时，可见页面优先于隐藏页面。
	const visibleId = "10000000-0000-4000-8000-000000000006";
	const hidden = makeHotkeyShot(visibleId, { hotkeyFocused: false, hotkeyLastFocusAt: 0, hotkeyVisible: false });
	const hiddenRun = hidden.run();
	await sleep(15);
	const shown = makeHotkeyShot(visibleId, { hotkeyFocused: false, hotkeyLastFocusAt: 0, hotkeyVisible: true });
	await Promise.all([hiddenRun, shown.run()]);
	assert.equal(shown.state.status, 200, "visible page must win when activity ties");
	assert.equal(hidden.state.status, 204, "hidden page must lose to a visible page");
	console.log("ok — hotkey arbitration: visible page wins an activity tie");

	// 隐藏页仍可执行（Web 版切到别的标签页后 DSH 页就是 hidden），多个隐藏页按最近激活时间裁决。
	const hiddenOnlyId = "10000000-0000-4000-8000-000000000007";
	const hiddenOlder = makeHotkeyShot(hiddenOnlyId, { hotkeyFocused: false, hotkeyLastFocusAt: 300, hotkeyVisible: false });
	const hiddenOlderRun = hiddenOlder.run();
	await sleep(15);
	const hiddenNewer = makeHotkeyShot(hiddenOnlyId, { hotkeyFocused: false, hotkeyLastFocusAt: 400, hotkeyVisible: false });
	await Promise.all([hiddenOlderRun, hiddenNewer.run()]);
	assert.equal(hiddenNewer.state.status, 200, "hidden pages must still be able to capture");
	assert.equal(hiddenOlder.state.status, 204, "older hidden page must lose");
	console.log("ok — hotkey arbitration: hidden pages still work and use recency");
}

// 跨站请求要被拒
{
	const { state, run } = callHandler(capture, { body: {}, headers: { origin: "https://evil.example" } });
	await run();
	assert.equal(state.status, 403);
	console.log("ok — cross-origin rejected");
}

// record：没进消息就不记账
{
	const { state, run } = callHandler(record, {
		body: { sessionId: "test-session", sha256: "a".repeat(64), inserted: false },
	});
	await run();
	assert.equal(state.status, 200);
	assert.equal(JSON.parse(Buffer.concat(state.chunks).toString()).recorded, false);
	assert.deepEqual(await readLedger(), []);
	console.log("ok — record skips captures that never reached a message");
}

// record：进了消息才记账，且 object 只有文件真存在时才是路径
{
	const sha = "b".repeat(64);
	const { state, run } = callHandler(record, {
		body: { sessionId: "test-session", sha256: sha, fileName: "screenshot-2026-11-01_07-30-00.png", bytes: 1234, width: 800, height: 600, inserted: true },
	});
	await run();
	assert.equal(state.status, 200);
	const ledger = await readLedger();
	assert.equal(ledger.length, 1);
	assert.equal(ledger[0].sha256, sha);
	assert.equal(ledger[0].object, null, "object must be null when the attachment file is absent");
	assert.equal(ledger[0].objectPresent, false);
	assert.equal(ledger[0].width, 800);
	console.log("ok — record writes one truthful entry");
}

// record：并发十次不漏条目（读-改-写串行化）
{
	const before = (await readLedger()).length;
	const calls = [];
	for (let i = 0; i < 10; i += 1) {
		const { state, run } = callHandler(record, {
			body: { sessionId: "test-session", sha256: String(i).padStart(64, "c"), inserted: true },
		});
		calls.push(run().then(() => assert.equal(state.status, 200)));
	}
	await Promise.all(calls);
	const after = await readLedger();
	assert.equal(after.length, before + 10, `expected ${before + 10} entries, got ${after.length}`);
	console.log("ok — 10 concurrent records all landed");
}

// record：坏请求被拒
{
	for (const body of [{}, { sha256: "not-a-hash", inserted: true }, { sessionId: "test-session", sha256: "d".repeat(64) }]) {
		const { state, run } = callHandler(record, { body });
		await run();
		assert.ok(state.status === 400 || state.status === 200, "bad record must not 500");
	}
	console.log("ok — malformed record requests rejected cleanly");
}

// record：记账在途会话被关闭——锁内校验发现会话已不存在，不再把条目写回旧账本
{
	const before = await readLedger();
	sessionResolveBudget = 1;
	const { state, run } = callHandler(record, {
		body: { sessionId: "test-session", sha256: "e".repeat(64), inserted: true },
	});
	try {
		await run();
	} finally {
		sessionResolveBudget = Infinity;
	}
	assert.equal(state.status, 200);
	const payload = JSON.parse(Buffer.concat(state.chunks).toString());
	assert.equal(payload.recorded, false);
	assert.equal(payload.ledgerSaved, false);
	assert.equal(payload.reason, "session-unavailable");
	assert.equal((await readLedger()).length, before.length, "a closed session must not gain a ghost ledger entry");
	console.log("ok — record does not append after the session disappears mid-request");
}

// record：记账在途会话换到别的目录（例如被移入回收站）——改写到新账本，旧账本不追加
{
	const dirA = await mkdtemp(join(tmpdir(), "dsh-shot-dirA-"));
	const dirB = await mkdtemp(join(tmpdir(), "dsh-shot-dirB-"));
	const before = (await readLedger()).length;
	workingDirectorySequence = [dirA, dirB];
	const { state, run } = callHandler(record, {
		body: { sessionId: "test-session", sha256: "f".repeat(64), inserted: true },
	});
	try {
		await run();
	} finally {
		workingDirectorySequence = null;
	}
	assert.equal(state.status, 200);
	const payload = JSON.parse(Buffer.concat(state.chunks).toString());
	assert.equal(payload.recorded, true);
	assert.equal(payload.ledgerSaved, true);
	assert.equal((await readLedger()).length, before, "the old ledger directory must not receive the entry");
	const ledgerB = JSON.parse(await readFile(join(dirB, "screenshots.json"), "utf8"));
	assert.equal(ledgerB.length, 1);
	assert.equal(ledgerB[0].sessionId, "test-session");
	assert.equal(ledgerB[0].sha256, "f".repeat(64));
	await assert.rejects(readFile(join(dirA, "screenshots.json"), "utf8"), (error) => error?.code === "ENOENT");
	await rm(dirA, { recursive: true, force: true });
	await rm(dirB, { recursive: true, force: true });
	console.log("ok — record follows a session moved to another working directory");
}

// record：附件库对象路径遵循 DSH_HOME（与 dsh-destroyer 的清理口径一致）
{
	const previousDshHome = process.env.DSH_HOME;
	const isolatedHome = await mkdtemp(join(tmpdir(), "dsh-shot-home-"));
	process.env.DSH_HOME = isolatedHome;
	try {
		const sha = "9".repeat(64);
		const objectDir = join(isolatedHome, "attachments", "v1", "objects", sha.slice(0, 2));
		await mkdir(objectDir, { recursive: true });
		await writeFile(join(objectDir, sha), "png-bytes");
		const { state, run } = callHandler(record, {
			body: { sessionId: "test-session", sha256: sha, inserted: true },
		});
		await run();
		const payload = JSON.parse(Buffer.concat(state.chunks).toString());
		assert.equal(payload.objectPresent, true);
		const ledger = await readLedger();
		const entry = ledger[ledger.length - 1];
		assert.equal(entry.sha256, sha);
		assert.equal(entry.object, join(objectDir, sha));
		assert.equal(entry.objectPresent, true);
	} finally {
		delete process.env.DSH_HOME;
		if (previousDshHome !== undefined) process.env.DSH_HOME = previousDshHome;
		await rm(isolatedHome, { recursive: true, force: true });
	}
	console.log("ok — record resolves the attachment object under DSH_HOME");
}

await rm(ledgerDir, { recursive: true, force: true });
console.log("all tests passed");

// 常驻助手是子进程，会让 node 的事件循环一直活着；测试跑完直接退出
process.exit(0);
