import assert from "node:assert/strict";
import { mkdtemp, mkdir, readFile, readdir, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { appendShotIndex, writeLedgerEntry } from "./screenshot-ledger.js";
import { withScreenshotLedgerLock, screenshotLedgerLockPath } from "./screenshot-ledger-lock.js";

const home = await mkdtemp(join(tmpdir(), "dsh-shot-ledger-lock-"));
const logs = [];
const logger = {
	info: (message) => logs.push({ level: "info", message }),
	warn: (message) => logs.push({ level: "warn", message }),
	error: (message) => logs.push({ level: "error", message }),
};
const entry = (sessionId, file = `${sessionId}.png`) => ({
	at: "2026-12-28T04:30:00.000Z",
	file,
	sha256: "f".repeat(64),
	bytes: 42,
	width: 100,
	height: 80,
	sessionId,
	title: `title-${sessionId}`,
	object: null,
	objectPresent: false,
	via: "attached",
});
const exists = (path) => stat(path).then(() => true, () => false);
const readLedger = async (directory) => JSON.parse(await readFile(join(directory, "screenshots.json"), "utf8"));
const writeLedger = async (directory, entries) => {
	await mkdir(directory, { recursive: true });
	const file = join(directory, "screenshots.json");
	await writeFile(file, `${JSON.stringify(entries, null, 2)}\n`, "utf8");
	return file;
};
const assertNoLeftovers = async (directory) => {
	const names = await readdir(directory);
	assert.equal(names.some((name) => name.endsWith(".tmp") || name.includes(".lock")), false, `临时/锁残留：${names.join(", ")}`);
};

try {
	// 1. 并发追加（进程内队列 + 跨进程写锁）：不丢任何条目。
	const concurrent = join(home, "concurrent");
	await mkdir(concurrent, { recursive: true });
	const ids = Array.from({ length: 20 }, (_, index) => `session-shot-${index}`);
	const results = await Promise.all(ids.map((id) => appendShotIndex(concurrent, entry(id), logger)));
	assert.equal(results.every((result) => result?.ok === true), true);
	const afterConcurrent = await readLedger(concurrent);
	assert.equal(afterConcurrent.length, ids.length);
	for (const id of ids) assert.equal(afterConcurrent.some((item) => item.sessionId === id), true, `${id} missing`);
	await assertNoLeftovers(concurrent);

	// 2. 已有合法账本：保留旧条目再追加。
	const existing = join(home, "existing");
	const existingFile = await writeLedger(existing, [entry("session-old")]);
	await writeFile(existingFile, `${JSON.stringify([entry("session-old")], null, 2)}\n`, "utf8");
	const appended = await appendShotIndex(existing, entry("session-new"), logger);
	assert.equal(appended.ok, true);
	assert.deepEqual((await readLedger(existing)).map((item) => item.sessionId), ["session-old", "session-new"]);

	// 3. 损坏 JSON / 非数组绝不覆盖，错误对上层可见；修复文件后队列继续工作。
	const badJson = join(home, "bad-json");
	await mkdir(badJson, { recursive: true });
	const badJsonFile = join(badJson, "screenshots.json");
	await writeFile(badJsonFile, "{ not json", "utf8");
	const badJsonResult = await writeLedgerEntry(badJson, entry("session-bad"), logger);
	assert.equal(badJsonResult.ok, false);
	assert.equal(badJsonResult.code, "invalid-json");
	assert.equal(await readFile(badJsonFile, "utf8"), "{ not json");
	assert.equal(await exists(screenshotLedgerLockPath(badJsonFile)), false);
	assert.equal(await exists(join(badJson, ".screenshots.json.lock")), false);
	assert.equal(logs.some((line) => line.level === "warn" && /not valid JSON/u.test(line.message)), true);

	const notArray = join(home, "not-array");
	await mkdir(notArray, { recursive: true });
	const notArrayFile = join(notArray, "screenshots.json");
	await writeFile(notArrayFile, '{"screenshots":[]}', "utf8");
	const notArrayResult = await writeLedgerEntry(notArray, entry("session-bad"), logger);
	assert.equal(notArrayResult.ok, false);
	assert.equal(notArrayResult.code, "not-array");
	assert.equal(await readFile(notArrayFile, "utf8"), '{"screenshots":[]}');
	assert.equal(logs.some((line) => line.level === "warn" && /not a JSON array/u.test(line.message)), true);

	// 队列在失败后仍可继续；把文件修好后下一次追加成功。
	await writeFile(badJsonFile, "[]\n", "utf8");
	const repaired = await appendShotIndex(badJson, entry("session-after-fix"), logger);
	assert.equal(repaired.ok, true);
	assert.deepEqual((await readLedger(badJson)).map((item) => item.sessionId), ["session-after-fix"]);
	await assertNoLeftovers(badJson);
	await assertNoLeftovers(notArray);

	// 4. 写锁被占时追加等待，不会在锁外覆盖；释放后追加成功。
	const locked = join(home, "locked");
	await writeLedger(locked, [entry("session-holder-other")]);
	const targetFile = join(locked, "screenshots.json");
	let entered;
	const enteredPromise = new Promise((resolve) => { entered = resolve; });
	let releaseGate;
	const gate = new Promise((resolve) => { releaseGate = resolve; });
	const holder = withScreenshotLedgerLock(targetFile, async () => {
		entered();
		await gate;
	}, { timeoutMs: 1000 });
	await enteredPromise;
	const waitingAppend = appendShotIndex(locked, entry("session-waiter"), logger);
	await new Promise((resolve) => setTimeout(resolve, 120));
	assert.equal(await exists(screenshotLedgerLockPath(targetFile)), true, "holder lock should exist while append waits");
	assert.equal((await readLedger(locked)).some((item) => item.sessionId === "session-waiter"), false, "append must not write outside the lock");
	releaseGate();
	await holder;
	const waitedResult = await waitingAppend;
	assert.equal(waitedResult.ok, true);
	const afterWait = await readLedger(locked);
	assert.deepEqual(afterWait.map((item) => item.sessionId), ["session-holder-other", "session-waiter"]);
	await assertNoLeftovers(locked);

	// 5. 锁内校验（会话仍指向同一目录）：校验失败就不追加、不创建/改写账本；校验必须持锁后才执行。
	{
	const gated = join(home, "gated");
	await mkdir(gated, { recursive: true });
	let validated = 0;
	const rejected = await writeLedgerEntry(gated, entry("session-gated"), logger, {
		validate: () => {
			validated += 1;
			return false;
		},
	});
	assert.equal(rejected.ok, false);
	assert.equal(rejected.code, "target-changed");
	assert.equal(validated, 1);
	assert.equal(await exists(join(gated, "screenshots.json")), false, "rejected append must not create a ledger");
	await assertNoLeftovers(gated);

	const gatedFile = await writeLedger(gated, [entry("session-gated-holder")]);
	let gateEntered;
	const gateEnteredPromise = new Promise((resolve) => { gateEntered = resolve; });
	let releaseGate;
	const gate = new Promise((resolve) => { releaseGate = resolve; });
	const gateHolder = withScreenshotLedgerLock(gatedFile, async () => {
		gateEntered();
		await gate;
	}, { timeoutMs: 1000 });
	await gateEnteredPromise;
	let sawLockDuringValidate = false;
	let validateStarted = false;
	const gatedAppend = writeLedgerEntry(gated, entry("session-gated-next"), logger, {
		validate: async () => {
			validateStarted = true;
			sawLockDuringValidate = await exists(screenshotLedgerLockPath(gatedFile));
			return true;
		},
	});
	await new Promise((resolve) => setTimeout(resolve, 100));
	assert.equal(validateStarted, false, "validate must wait until the write lock is held");
	releaseGate();
	await gateHolder;
	const gatedResult = await gatedAppend;
	assert.equal(gatedResult.ok, true);
	assert.equal(sawLockDuringValidate, true, "validate must run inside the lock");
	assert.deepEqual((await readLedger(gated)).map((item) => item.sessionId), ["session-gated-holder", "session-gated-next"]);
	await assertNoLeftovers(gated);
	}

	console.log(`test-ledger: concurrent appends, existing ledger preservation, corrupt-file protection, and lock-blocked append passed (${ids.length} concurrent entries)`);
} finally {
	await rm(home, { recursive: true, force: true });
}
