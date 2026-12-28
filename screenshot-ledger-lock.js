/**
 * dsh-print-screen / dsh-destroyer 的 screenshots.json 账本写锁。
 *
 * 协议：每个规范化后的账本路径对应一个同目录的 `.screenshots.json.lock` 目录，
 * 目录里的 owner.json 记录持有者。两个插件必须遵守同一协议；本文件在
 * dsh-destroyer 与 dsh-print-screen 中保持逐字节一致。
 *
 * 锁只在“读取—修改—写回”期间持有；dsh-print-screen 追加记录和
 * dsh-destroyer 删除条目都在同一把锁内完成。写文件使用同目录临时文件加
 * 原子重命名，损坏的报告仍由调用方拒绝覆盖。
 *
 * stale 锁只在能证明无活跃持有者时才回收：同一主机且同一启动期内 PID 已退出，
 * 或 owner.json 中的启动时间与当前启动时间明显不同（上一次启动遗留）。不同主机、
 * 活跃 PID、损坏或正在初始化的锁都不会被强行接管。
 */
import { randomUUID } from "node:crypto";
import { hostname, uptime } from "node:os";
import { mkdir, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";

export const SCREENSHOT_LEDGER_LOCK_VERSION = 1;
export const SCREENSHOT_LEDGER_LOCK_PROTOCOL = "dsh-screenshot-ledger-lock/1";
export const SCREENSHOT_LEDGER_LOCK_DIR = ".screenshots.json.lock";

const OWNER_FILE = "owner.json";
const HOSTNAME = hostname();
const DEFAULT_TIMEOUT_MS = 2000;
const DEFAULT_RETRY_MS = 25;
const DEFAULT_MAX_RETRY_MS = 250;
const DEFAULT_INCOMPLETE_STALE_MS = 5000;
const BOOT_TIME_TOLERANCE_MS = 30_000;
const RENAME_RETRY_CODES = new Set(["EPERM", "EBUSY"]);
const sleep = (ms) => new Promise((resolveSleep) => setTimeout(resolveSleep, ms));

function currentBootTimeMs() {
	return Date.now() - uptime() * 1000;
}

function normalizeLedgerFile(ledgerFile) {
	return resolve(ledgerFile);
}

export function screenshotLedgerLockPath(ledgerFile) {
	return join(dirname(normalizeLedgerFile(ledgerFile)), SCREENSHOT_LEDGER_LOCK_DIR);
}

async function pathPresent(path) {
	try {
		await stat(path);
		return true;
	} catch (error) {
		return error?.code !== "ENOENT";
	}
}

async function renameWithTransientRetry(source, destination) {
	let lastError;
	for (let attempt = 0; attempt < 5; attempt += 1) {
		try {
			await rename(source, destination);
			return;
		} catch (error) {
			lastError = error;
			if (!RENAME_RETRY_CODES.has(error?.code)) throw error;
			const sourceExists = await pathPresent(source);
			const destinationExists = await pathPresent(destination);
			if (!sourceExists && destinationExists) return;
			if (attempt === 4) throw error;
			await sleep(25 * (attempt + 1));
		}
	}
	throw lastError;
}

function processAlive(pid) {
	if (!Number.isSafeInteger(pid) || pid <= 0) return false;
	try {
		process.kill(pid, 0);
		return true;
	} catch (error) {
		return error?.code !== "ESRCH";
	}
}

async function readOwner(lockDir) {
	try {
		const raw = await readFile(join(lockDir, OWNER_FILE), "utf8");
		const owner = JSON.parse(raw);
		if (
			owner?.version !== SCREENSHOT_LEDGER_LOCK_VERSION ||
			owner?.protocol !== SCREENSHOT_LEDGER_LOCK_PROTOCOL ||
			typeof owner.token !== "string" ||
			owner.token === "" ||
			!Number.isSafeInteger(owner.pid) ||
			owner.pid <= 0 ||
			typeof owner.hostname !== "string" ||
			owner.hostname === "" ||
			!Number.isFinite(owner.bootTimeMs) ||
			typeof owner.createdAt !== "string" ||
			!Number.isFinite(Date.parse(owner.createdAt))
		) {
			return undefined;
		}
		return owner;
	} catch {
		return undefined;
	}
}

function isSameHost(owner) {
	return owner.hostname.toLowerCase() === HOSTNAME.toLowerCase();
}

function isStaleLock(info, owner, incompleteStaleMs) {
	if (owner === undefined) {
		// 可能是另一个进程刚 mkdir、还没写完 owner.json；只有明显超过初始化窗口才回收。
		return Date.now() - info.mtimeMs >= incompleteStaleMs;
	}
	if (!isSameHost(owner)) return false;
	if (Math.abs(currentBootTimeMs() - owner.bootTimeMs) > BOOT_TIME_TOLERANCE_MS) return true;
	return !processAlive(owner.pid);
}

function sameObservedOwner(observed, moved) {
	if (observed === undefined) return moved === undefined;
	return moved !== undefined && moved.token === observed.token;
}

/**
 * 回收一把被判定为 stale 的锁。
 *
 * 先用原子 rename 把锁目录挪到隔离名，再核对隔离目录里的 owner 是否仍是我们
 * 刚检查的那一把：如果期间锁已经被另一个活跃实例换掉，就把它放回原位，绝不删除。
 * 这样两个同时回收同一把死锁的竞争者不会互相删掉对方刚拿到的锁。
 */
async function reclaimStaleLock(lockDir, observedOwner) {
	const quarantine = `${lockDir}.stale-${process.pid}-${randomUUID()}`;
	try {
		await renameWithTransientRetry(lockDir, quarantine);
	} catch (error) {
		if (error?.code === "ENOENT") return;
		throw error;
	}
	const movedOwner = await readOwner(quarantine);
	if (sameObservedOwner(observedOwner, movedOwner)) {
		await rm(quarantine, { recursive: true, force: true, maxRetries: 3, retryDelay: 25 });
		return;
	}
	try {
		await renameWithTransientRetry(quarantine, lockDir);
	} catch (error) {
		throw new Error(
			`screenshot ledger 锁回收时发现锁已被替换，且回滚失败；隔离现场保留在 ${quarantine}：${error.message}`,
			{ cause: error },
		);
	}
}

/**
 * 获取单个账本的跨进程写锁。成功返回 { lockDir, owner }；失败抛出：
 * - code=screenshot-ledger-busy：有活跃持有者，或等待超过 timeoutMs；
 * - 其它文件系统错误原样抛出。
 */
export async function acquireScreenshotLedgerLock(ledgerFile, options = {}) {
	const lockDir = screenshotLedgerLockPath(ledgerFile);
	const timeoutMs = Number.isFinite(options.timeoutMs) ? Math.max(0, options.timeoutMs) : DEFAULT_TIMEOUT_MS;
	const retryMs = Number.isFinite(options.retryMs) ? Math.max(1, options.retryMs) : DEFAULT_RETRY_MS;
	const maxRetryMs = Number.isFinite(options.maxRetryMs) ? Math.max(retryMs, options.maxRetryMs) : DEFAULT_MAX_RETRY_MS;
	const incompleteStaleMs = Number.isFinite(options.incompleteStaleMs)
		? Math.max(0, options.incompleteStaleMs)
		: DEFAULT_INCOMPLETE_STALE_MS;
	const owner = {
		version: SCREENSHOT_LEDGER_LOCK_VERSION,
		protocol: SCREENSHOT_LEDGER_LOCK_PROTOCOL,
		token: `${process.pid}-${randomUUID()}`,
		pid: process.pid,
		hostname: HOSTNAME,
		bootTimeMs: Math.round(currentBootTimeMs()),
		createdAt: new Date().toISOString(),
	};
	const deadline = Date.now() + timeoutMs;
	let attempt = 0;
	for (;;) {
		let created = false;
		try {
			await mkdir(lockDir);
			created = true;
		} catch (error) {
			if (error?.code !== "EEXIST") throw error;
		}
		if (created) {
			try {
				await writeFile(join(lockDir, OWNER_FILE), `${JSON.stringify(owner, null, 2)}\n`, {
					encoding: "utf8",
					flag: "wx",
				});
				return { lockDir, owner };
			} catch (error) {
				await rm(lockDir, { recursive: true, force: true }).catch(() => {});
				throw error;
			}
		}
		const info = await stat(lockDir).catch((error) => {
			if (error?.code === "ENOENT") return undefined;
			throw error;
		});
		if (info === undefined) continue;
		const observedOwner = await readOwner(lockDir);
		if (isStaleLock(info, observedOwner, incompleteStaleMs)) {
			await reclaimStaleLock(lockDir, observedOwner);
			continue;
		}
		const remaining = deadline - Date.now();
		if (remaining <= 0) {
			const failure = new Error(
				`screenshots.json 账本写锁被占用${observedOwner === undefined ? "（持有者信息尚未写完或不可读）" : `（PID ${observedOwner.pid}）`}：${lockDir}`,
			);
			failure.code = "screenshot-ledger-busy";
			failure.retryable = true;
			failure.lockPath = lockDir;
			if (observedOwner !== undefined) failure.owner = { pid: observedOwner.pid, hostname: observedOwner.hostname };
			throw failure;
		}
		attempt += 1;
		const delay = Math.min(maxRetryMs, retryMs * (1.5 ** Math.min(attempt - 1, 10)));
		await sleep(Math.min(delay, remaining));
	}
}

export async function releaseScreenshotLedgerLock(held, logger) {
	const current = await readOwner(held.lockDir);
	if (current?.token !== held.owner.token) {
		logger?.warn?.(`screenshot ledger 锁 token 已变化，未删除锁目录（可能已被回收）：${held.lockDir}`);
		return false;
	}
	try {
		await rm(held.lockDir, { recursive: true, force: true, maxRetries: 3, retryDelay: 25 });
		return true;
	} catch (error) {
		logger?.warn?.(`screenshot ledger 锁释放失败 ${held.lockDir}：${error.message}`);
		return false;
	}
}

/**
 * 在单个账本的写锁内执行 operation。锁只覆盖 operation 的读取—修改—写回；
 * finally 中只释放自己 token 的锁。等待与 stale 回收都有界。
 */
export async function withScreenshotLedgerLock(ledgerFile, operation, options = {}) {
	const held = await acquireScreenshotLedgerLock(ledgerFile, options);
	try {
		return await operation();
	} finally {
		await releaseScreenshotLedgerLock(held, options.logger);
	}
}

/** 同目录临时文件 + 原子重命名写回；失败时清理临时文件。 */
export async function writeFileAtomically(file, data) {
	const target = normalizeLedgerFile(file);
	const temporary = `${target}.${process.pid}.${randomUUID()}.tmp`;
	try {
		await writeFile(temporary, data, { encoding: "utf8", flag: "wx" });
		await renameWithTransientRetry(temporary, target);
	} catch (error) {
		await rm(temporary, { force: true }).catch(() => {});
		throw error;
	}
}

/** 仅供测试注入受控时间/进程状态；生产代码不调用。 */
export const __test = {
	currentBootTimeMs,
	processAlive,
	isStaleLock,
	readOwner,
};
