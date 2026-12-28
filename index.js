/**
 * dsh-print-screen —— 宿主半边
 *
 * 给输入框的「截图」按钮弹一次微信式截图：
 *   POST /api/dsh-print-screen/capture   { hide?: boolean, delayMs?: number }
 *     → 裁剪后的 image/png；用户取消 → 204
 *   GET  /api/dsh-print-screen/health    → 自检（含常驻助手状态）
 *
 * 只有一套截图实现：常驻助手 helper.ps1 —— 只启动一次、常驻读 stdin。
 * WinForms / P-Invoke / DIB 缓冲保持预热，冻结窗体及专用 GDI 对象每张重建；
 * 同一次热键广播在多个页面间先按焦点/最近激活/可见性做短暂仲裁再按事件编号去重，
 * 宿主同时用互斥锁保证一次只执行一张截图；账本追加使用跨进程写锁。
 *
 * DPI 处理、逐屏拼接都在 helper.ps1 里。
 */
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join, isAbsolute, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createHash, randomUUID } from "node:crypto";
import { createInterface } from "node:readline";
import { appendShotIndex } from "./screenshot-ledger.js";

export const name = "dsh-print-screen";
export const inject = ["webServer"];

const API_BASE = "/api/dsh-print-screen";
const HELPER_SCRIPT = fileURLToPath(new URL("./helper.ps1", import.meta.url));
const HELPER_READY_TIMEOUT_MS = 10_000;
// 客户端 120 秒后会 abort；服务端略早超时并杀掉卡死的助手，保证用户能重试时互斥锁已经释放。
const HELPER_REQUEST_TIMEOUT_MS = 115_000;

/**
 * 全局热键的推送通道：客户端用 EventSource 挂在 GET /events 上，
 * 助手按下 OS 级热键后（DSH 可能没有焦点，keydown 收不到）由宿主转发。
 */
const hotkeySubscribers = new Set();
const hotkeyClaims = new Map();
const hotkeyBatches = new Map();
const hotkeyExpectations = new Map();
const HOTKEY_ARBITRATION_MS = 80;
const HOTKEY_ARBITRATION_MAX_MS = 250;
const HOTKEY_EXPECTATION_TTL_MS = 5_000;
const HOTKEY_CLAIM_TTL_MS = 300_000;
let captureInFlight = false;
let pluginDisposed = false;

function normalizeHotkeyId(value) {
	return typeof value === "string" &&
		/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu.test(value)
		? value.toLowerCase()
		: undefined;
}

/** 提取页面上报的优先级：是否持有焦点、最近一次激活时间、是否可见；字段非法时按最低优先级。 */
function parseHotkeyPriority(body) {
	const raw = body.hotkeyLastFocusAt;
	return {
		focused: body.hotkeyFocused === true,
		lastFocusAt:
			typeof raw === "number" && Number.isFinite(raw)
				? Math.max(0, Math.min(Math.floor(raw), Number.MAX_SAFE_INTEGER))
				: 0,
		visible: body.hotkeyVisible === true,
	};
}

/**
 * 同一次热键广播会同时到达多个 DSH 页面。广播时记下应响应的订阅者数量；
 * 各页面（有 composer 的发截图请求，没有的/正在截图的发 decline）都报到后，
 * 再按“焦点 → 最近激活 → 是否可见”选优先级最高的执行。所有响应最多等 250ms。
 * 不直接丢弃隐藏页面：Web 版切到别的标签页后，DSH 页面本来就会变成 hidden，
 * 那时仍要靠最近激活时间来选中正确的 DSH 页。窗口结束即写入 claims，之后延迟
 * 到达的重复请求仍然静默忽略。
 */
function requestHotkeyTurn(id, priority, options = {}) {
	if (hotkeyClaims.has(id)) return Promise.resolve(false);
	const decline = options.decline === true;
	if (decline && !hotkeyBatches.has(id) && !hotkeyExpectations.has(id)) return Promise.resolve(false);
	let batch = hotkeyBatches.get(id);
	if (batch === undefined) {
		const expectation = hotkeyExpectations.get(id);
		if (expectation !== undefined) {
			clearTimeout(expectation.timer);
			hotkeyExpectations.delete(id);
		}
		const expected = expectation?.expected ?? 0;
		batch = { candidates: [], timer: null, expected, received: 0 };
		batch.timer = setTimeout(
			() => settleHotkeyBatch(id),
			expected > 0 ? HOTKEY_ARBITRATION_MAX_MS : HOTKEY_ARBITRATION_MS,
		);
		batch.timer.unref?.();
		hotkeyBatches.set(id, batch);
	}
	const promise = new Promise((resolve) => {
		batch.candidates.push({ priority, resolve, decline });
	});
	batch.received += 1;
	if (batch.expected > 0 && batch.received >= batch.expected) {
		clearTimeout(batch.timer);
		settleHotkeyBatch(id);
	}
	return promise;
}

function settleHotkeyBatch(id) {
	const batch = hotkeyBatches.get(id);
	if (batch === undefined) return;
	hotkeyBatches.delete(id);
	let winner = -1;
	for (let index = 0; index < batch.candidates.length; index += 1) {
		if (batch.candidates[index].decline) continue;
		if (winner === -1) {
			winner = index;
			continue;
		}
		const candidate = batch.candidates[index].priority;
		const best = batch.candidates[winner].priority;
		if (candidate.focused !== best.focused) {
			if (candidate.focused) winner = index;
		} else if (candidate.lastFocusAt !== best.lastFocusAt) {
			if (candidate.lastFocusAt > best.lastFocusAt) winner = index;
		} else if (candidate.visible !== best.visible) {
			if (candidate.visible) winner = index;
		}
	}
	const timer = setTimeout(() => hotkeyClaims.delete(id), HOTKEY_CLAIM_TTL_MS);
	timer.unref?.();
	hotkeyClaims.set(id, timer);
	batch.candidates.forEach((candidate, index) => candidate.resolve(index === winner));
}

/** 插件卸载/热重载时，别让等待仲裁的请求永远挂着，也别留下旧定时器。 */
function clearHotkeyState() {
	for (const timer of hotkeyClaims.values()) clearTimeout(timer);
	hotkeyClaims.clear();
	for (const batch of hotkeyBatches.values()) {
		clearTimeout(batch.timer);
		for (const candidate of batch.candidates) candidate.resolve(false);
	}
	hotkeyBatches.clear();
	for (const expectation of hotkeyExpectations.values()) clearTimeout(expectation.timer);
	hotkeyExpectations.clear();
}

function broadcastHotkey() {
	const id = randomUUID();
	let delivered = 0;
	for (const res of [...hotkeySubscribers]) {
		try {
			res.write(`event: hotkey\ndata: ${JSON.stringify({ id })}\n\n`);
			delivered += 1;
		} catch {
			hotkeySubscribers.delete(res);
		}
	}
	if (delivered > 0) {
		const timer = setTimeout(() => {
			if (hotkeyExpectations.get(id)?.timer === timer) hotkeyExpectations.delete(id);
		}, HOTKEY_EXPECTATION_TTL_MS);
		timer.unref?.();
		hotkeyExpectations.set(id, { expected: delivered, timer });
	}
	return id;
}

/**
 * 注册宿主路由，并把 disposer 交给当前插件的 effect。
 * webServer.register 返回的 disposer 不会自动随 ctx 卸载执行；不绑定的话，
 * 热重载时旧路由仍留在表里，新实例会因 duplicate exact route 无法激活。
 */
function registerRoute(ctx, label, route) {
	if (typeof ctx.effect === "function") {
		ctx.effect(() => ctx.webServer.register(route), label);
		return;
	}
	ctx.webServer.register(route);
}

function sendJson(res, status, payload) {
	if (res.writableEnded || res.destroyed) return;
	const body = Buffer.from(JSON.stringify(payload), "utf8");
	res.writeHead(status, {
		"Content-Type": "application/json; charset=utf-8",
		"Content-Length": String(body.length),
		"Cache-Control": "no-store",
	});
	res.end(body);
}

async function readJsonBody(req, limit = 8 * 1024) {
	if (!String(req.headers["content-type"] ?? "").includes("application/json")) return {};
	let text = "";
	for await (const chunk of req) {
		text += chunk;
		if (text.length > limit) throw new Error("请求体过大");
	}
	text = text.trim();
	if (text === "") return {};
	const parsed = JSON.parse(text);
	return parsed !== null && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {};
}

/** 只放行同源请求：带 Origin 时必须和 Host 对得上。 */
function isSameOrigin(req) {
	const origin = req.headers.origin;
	if (typeof origin !== "string" || origin === "") return true;
	try {
		return new URL(origin).host === req.headers.host;
	} catch {
		return false;
	}
}

/** 从 PNG 的 IHDR 里读宽高；不是 PNG 就返回 undefined。 */
function pngSize(buffer) {
	if (buffer.length < 24) return undefined;
	const signature = buffer.subarray(0, 8);
	if (signature.toString("hex") !== "89504e470d0a1a0a") return undefined;
	return { width: buffer.readUInt32BE(16), height: buffer.readUInt32BE(20) };
}

/**
 * 把截图另存一份到会话目录（客户端传当前会话的 cwd + 时间戳文件名）。
 * 目录不存在、不是目录、文件名不合法、写入失败都静默跳过——截图本身照常返回。
 * @returns {Promise<string | undefined>} 实际写出的绝对路径
 */
/** 允许的会话目录副本文件名：必须以字母数字/下划线开头，不允许出现 `..`。 */
const SAFE_PNG_NAME = /^[\w-][\w.\- ]{0,118}\.png$/iu;

async function saveToSession(buffer, dir, fileName) {
	if (typeof dir !== "string" || dir === "" || !isAbsolute(dir)) return undefined;
	if (typeof fileName !== "string" || !SAFE_PNG_NAME.test(fileName) || fileName.includes("..")) return undefined;
	try {
		const info = await stat(dir);
		if (!info.isDirectory()) return undefined;
	} catch {
		return undefined;
	}

	const base = fileName.replace(/\.png$/iu, "");
	let target = join(dir, `${base}.png`);
	for (let attempt = 1; attempt < 50; attempt += 1) {
		try {
			await writeFile(target, buffer, { flag: "wx" });
			return target;
		} catch (error) {
			if (error?.code !== "EEXIST") return undefined;
			target = join(dir, `${base}-${attempt}.png`);
		}
	}
	return undefined;
}

/**
 * 会话当前目录：和 dsh-session-folder 同一口径，读宿主 workingDirectory 的投影。
 * 会话 header.cwd 是不可变的工作区根，只有投影反映“当前真正在用的目录”。
 * 取不到返回 undefined，由前端传来的 saveDir 兜底。
 */
function workingDirectoryService(ctx) {
	try {
		const direct = ctx.get?.("workingDirectory");
		if (direct !== undefined && direct !== null) return direct;
	} catch {
		/* 服务没注册就退回属性访问 */
	}
	return ctx.workingDirectory;
}

function resolveSessionDir(ctx, sessionId) {
	if (typeof sessionId !== "string" || sessionId === "") return undefined;
	try {
		const sessions = ctx.get?.("sessions");
		const session = sessions?.get?.(sessionId);
		if (session === undefined || session === null) return undefined;
		const dir = workingDirectoryService(ctx)?.get?.(session);
		return typeof dir === "string" && dir !== "" ? dir : undefined;
	} catch {
		return undefined;
	}
}

/** 两个目录是否指向同一位置（Windows 下大小写/混合斜杠/尾部斜杠等价）。 */
function sameDirectory(left, right) {
	if (typeof left !== "string" || typeof right !== "string" || left === "" || right === "") return false;
	const normalize = (value) => resolve(value).replace(/[\\/]+$/u, "").toLowerCase();
	try {
		return normalize(left) === normalize(right);
	} catch {
		return left === right;
	}
}

/** 与 dsh-destroyer 相同口径：附件库位置跟随 DSH_HOME，回退到 ~/.dsh。 */
function dshHome() {
	return process.env.DSH_HOME || join(homedir(), ".dsh");
}

/** 内容哈希：附件库按它命名，索引里记它就能反查文件。 */
function sha256Hex(buffer) {
	return createHash("sha256").update(buffer).digest("hex");
}

/** 会话标题（取不到就算了，索引里这一项为 null）。 */
function resolveSessionTitle(ctx, sessionId) {
	try {
		const session = ctx.get?.("sessions")?.get?.(sessionId);
		if (session === undefined || session === null) return undefined;
		const title = ctx.get?.("sessionTitle")?.get?.(session);
		return typeof title?.title === "string" ? title.title : undefined;
	} catch {
		return undefined;
	}
}

// ------------------------------------------------------------ 常驻助手

/** @type {{ child: import("node:child_process").ChildProcess, pending: Map<string, {resolve: Function, reject: Function}>, ready: Promise<boolean>, dead: boolean } | null} */
let helper = null;
let helperSeq = 0;

/**
 * 解析 helper 的一行应答。成功/取消格式是 `id|ok|<matched>|<hideFailed>`
 * 或 `id|cancel|<matched>|<hideFailed>`（后两段可为空），错误格式是
 * `id|error|<base64 message>`。单独成函数便于测试。
 */
export function parseHelperReply(line) {
	const split = line.indexOf("|");
	if (split <= 0) return undefined;
	const id = line.slice(0, split);
	const rest = line.slice(split + 1).split("|");
	const status = rest[0];
	const message =
		status === "error" && rest[1] !== undefined ? Buffer.from(rest[1], "base64").toString("utf8") : undefined;
	const matched =
		status !== "error" && rest[1] !== undefined && /^\d+$/u.test(rest[1])
			? Number.parseInt(rest[1], 10)
			: undefined;
	const hideFailed =
		status !== "error" && rest[2] !== undefined && /^\d+$/u.test(rest[2])
			? Number.parseInt(rest[2], 10)
			: undefined;
	return { id, status, message, matched, hideFailed };
}

function startHelper() {
	const child = spawn(
		"powershell.exe",
		["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", HELPER_SCRIPT],
		{ stdio: ["pipe", "pipe", "ignore"], windowsHide: true },
	);
	const pending = new Map();
	let readyResolve;
	const ready = new Promise((resolve) => {
		readyResolve = resolve;
	});
	const state = {
		child,
		pending,
		ready,
		dead: false,
		stopping: false,
		send(line) {
			if (state.dead || state.stopping) throw new Error("截图助手已停止");
			child.stdin.write(`${line}\n`, (error) => {
				if (error) fail(error);
			});
		},
	};

	const fail = (error) => {
		if (state.dead) return;
		state.dead = true;
		readyResolve(false);
		for (const [, entry] of pending) entry.reject(error);
		pending.clear();
		if (helper === state) helper = null;
	};
	state.fail = fail;
	state.stop = (error = new Error("截图助手已停止")) => {
		if (state.stopping) return;
		state.stopping = true;
		fail(error);
		try {
			child.stdin.end("exit\n");
		} catch {
			/* 管道可能已断 */
		}
	};

	const lines = createInterface({ input: child.stdout });
	lines.on("line", (line) => {
		const trimmed = line.trim();
		if (trimmed === "ready") {
			readyResolve(true);
			return;
		}
		// 助手主动上报：用户按了全局热键（不是某次请求的应答）。
		// 没有前端在听（DSH 窗口关了）就别往下走，否则会弹一个没人接收的冻结画面。
		if (trimmed.startsWith("hotkey")) {
			if (hotkeySubscribers.size > 0) broadcastHotkey();
			return;
		}
		const reply = parseHelperReply(trimmed);
		if (reply === undefined) return;
		const entry = pending.get(reply.id);
		if (entry === undefined) return;
		pending.delete(reply.id);
		entry.resolve({
			status: reply.status,
			message: reply.message,
			matched: reply.matched,
			hideFailed: reply.hideFailed,
		});
	});

	// stdin/stdout 都必须有 error 监听：卸载或助手提前退出时，写已关闭管道会异步抛
	// ERR_STREAM_WRITE_AFTER_END，不能让它在宿主进程里变成未捕获异常。
	child.stdin.on("error", fail);
	child.stdio[1]?.on("error", fail);
	child.on("error", fail);
	child.on("exit", () => fail(new Error("截图助手进程退出")));
	return state;
}

function ensureHelper() {
	if (helper !== null && helper.dead !== true) return helper;
	helper = startHelper();
	return helper;
}

function stopHelper() {
	const current = helper;
	if (current === null) return;
	helper = null;
	const stopped = new Error("截图助手已停止");
	stopped.code = "helper-stopped";
	current.stop(stopped);
	const timer = setTimeout(() => {
		try {
			current.child.kill();
		} catch {
			/* 已退出 */
		}
	}, 1500);
	timer.unref?.();
}

/** 通过常驻助手截一次图；返回 { status: 'ok' | 'cancel' | 'error', message? }。 */
async function helperCapture({ hide, delayMs, outPath, selfTest = false }) {
	const state = ensureHelper();
	const ready = await Promise.race([
		state.ready,
		new Promise((resolve) => {
			const timer = setTimeout(() => resolve(false), HELPER_READY_TIMEOUT_MS);
			timer.unref?.();
		}),
	]);
	if (ready !== true) throw new Error("截图助手启动超时");

	const id = String(++helperSeq);
	return new Promise((resolve, reject) => {
		const timer = setTimeout(() => {
			state.pending.delete(id);
			const error = new Error("截图超时");
			error.code = "helper-timeout";
			// 卡死就杀掉助手并拒绝其它等待中的请求；下一次请求会重新拉起
			try {
				state.stop(error);
				state.child.kill();
			} catch {
				/* 已退出 */
			}
			reject(error);
		}, HELPER_REQUEST_TIMEOUT_MS);
		timer.unref?.();
		state.pending.set(id, {
			resolve: (value) => {
				clearTimeout(timer);
				resolve(value);
			},
			reject: (error) => {
				clearTimeout(timer);
				reject(error);
			},
		});
		try {
			state.send(
				`${id}|${hide ? 1 : 0}|${delayMs}|${Buffer.from(outPath, "utf8").toString("base64")}||${selfTest ? 1 : 0}`,
			);
		} catch (error) {
			clearTimeout(timer);
			state.pending.delete(id);
			reject(error);
		}
	});
}

// ---------------------------------------------------------------- capture

/** 弹一次微信式截图（冻结屏幕 → 拖框）。取消时返回 { cancelled: true }。 */
async function capture({ hide = true, delayMs = 30, selfTest = false } = {}, logger) {
	if (pluginDisposed) throw new Error("插件已卸载");
	if (process.platform !== "win32") throw new Error("截图目前只支持 Windows");
	const delay = Math.max(0, Math.min(2000, Number(delayMs) || 0));
	const dir = await mkdtemp(join(tmpdir(), "dsh-print-screen-"));
	const file = join(dir, `${randomUUID()}.png`);
	try {
		let lastError;
		for (let attempt = 0; attempt < 2; attempt += 1) {
			if (pluginDisposed) throw new Error("插件已卸载");
			try {
				const result = await helperCapture({ hide, delayMs: delay, outPath: file, selfTest });
				if (pluginDisposed) throw new Error("插件已卸载");
				if (result.status === "cancel") return { cancelled: true };
				if (result.status !== "ok") throw new Error(result.message ?? `截图助手返回 ${result.status}`);
				const buffer = await readFile(file);
				if (pluginDisposed) throw new Error("插件已卸载");
				const size = pngSize(buffer);
				if (size === undefined) throw new Error("截图助手没有产出有效 PNG");
				return {
					buffer,
					...size,
					matched: Number.isInteger(result.matched) ? result.matched : undefined,
					hideFailed: Number.isInteger(result.hideFailed) ? result.hideFailed : undefined,
				};
			} catch (error) {
				lastError = error;
				if (pluginDisposed) throw error;
				// 卡死超时后不再自动重试：否则会再占满一个超时周期，客户端早已放弃。
				if (error?.code === "helper-timeout") throw error;
				logger?.warn(`截图助手失败，重启后再试一次：${error?.message ?? error}`);
				// 只有一套截图实现：失败就重启助手重试，不再维护第二份脚本
				stopHelper();
			}
		}
		throw lastError ?? new Error("截图失败");
	} finally {
		await rm(dir, { recursive: true, force: true }).catch(() => {});
	}
}

export function apply(ctx) {
	const logger = ctx.logger(name);
	pluginDisposed = false;

	// 预热：等 DSH 报告就绪后再等 2.5 秒拉助手，避免在会话列表/索引加载的启动高峰
	// 同时拉起 PowerShell + WinForms（会额外占约 2 秒 CPU 和 180MB 内存）。
	// 没有 appReady 服务时退回原来的固定 2.5 秒；另设 30 秒兜底，防止 onReady 缺失或异常。
	// 用 effect 包住定时器和 ready 订阅：插件在就绪前被卸载/热重载时，不留下会拉新助手的定时器。
	const scheduleWarmup = () => {
		let started = false;
		let warmupTimer;
		let fallbackTimer;
		let readyCleanup;
		const startHelperLater = (delay = 2500) => {
			if (started || pluginDisposed) return;
			started = true;
			clearTimeout(fallbackTimer);
			warmupTimer = setTimeout(() => {
				if (pluginDisposed) return;
				try {
					ensureHelper()
						.ready.then((ok) => {
							if (ok) logger.info("截图助手已就绪");
							else logger.warn("截图助手启动失败，截图时会重启重试");
						})
						.catch(() => {});
				} catch (error) {
					logger.warn(`截图助手启动异常：${error?.message ?? error}`);
				}
			}, delay);
			warmupTimer.unref?.();
		};
		let waitsForReady = false;
		try {
			const appReady = ctx.get?.("appReady");
			if (appReady !== null && appReady !== undefined && typeof appReady.onReady === "function") {
				const cleanup = appReady.onReady(() => startHelperLater(2500));
				if (typeof cleanup === "function") readyCleanup = cleanup;
				waitsForReady = true;
			}
		} catch (error) {
			logger.warn(`截图助手预热等待 DSH 就绪失败，改用固定延时：${error?.message ?? error}`);
		}
		if (!waitsForReady) startHelperLater(2500);
		else {
			fallbackTimer = setTimeout(() => startHelperLater(2500), 30_000);
			fallbackTimer.unref?.();
		}
		return () => {
			started = true;
			clearTimeout(warmupTimer);
			clearTimeout(fallbackTimer);
			try {
				readyCleanup?.();
			} catch {
				/* 宿主已释放就绪订阅 */
			}
		};
	};
	if (process.platform === "win32") {
		if (typeof ctx.effect === "function") {
			ctx.effect(scheduleWarmup, "dsh-print-screen warm-up");
		} else {
			scheduleWarmup();
		}
	}

	ctx.effect?.(
		() => () => {
			pluginDisposed = true;
			stopHelper();
		},
		"dsh-print-screen helper",
	);

	ctx.effect?.(
		() => () => {
			for (const res of [...hotkeySubscribers]) {
				try {
					res.end();
				} catch {
					/* 连接已断 */
				}
			}
			hotkeySubscribers.clear();
			clearHotkeyState();
		},
		"dsh-print-screen hotkey",
	);

	// 全局热键推送：客户端用 EventSource 长连接挂在这里。
	// DSH 窗口没有焦点时渲染层收不到 keydown，只能由常驻助手抢 OS 热键再推过来。
	registerRoute(ctx, "dsh-print-screen events route", {
		kind: "exact",
		path: `${API_BASE}/events`,
		handler: (req, res) => {
			if (!isSameOrigin(req)) {
				sendJson(res, 403, { ok: false, code: "cross-origin", message: "已拒绝跨站请求" });
				return;
			}
			if (req.method !== "GET") {
				sendJson(res, 405, { ok: false, code: "method", message: "请用 GET" });
				return;
			}
			res.writeHead(200, {
				"Content-Type": "text/event-stream; charset=utf-8",
				"Cache-Control": "no-store",
				Connection: "keep-alive",
				"X-Accel-Buffering": "no",
			});
			res.write("retry: 2000\n\n");
			hotkeySubscribers.add(res);
			// 心跳：空闲长连接容易被中间层掐掉
			const keepAlive = setInterval(() => {
				try {
					res.write(": ping\n\n");
				} catch {
					hotkeySubscribers.delete(res);
				}
			}, 25_000);
			keepAlive.unref?.();
			const cleanup = () => {
				clearInterval(keepAlive);
				hotkeySubscribers.delete(res);
			};
			// 只在响应侧清理：req 的 "close" 在请求收完时就可能触发，
			// 用它清理会把长连接刚建立就摘掉，热键推送全部丢失。
			res.on("close", cleanup);
			res.on("error", cleanup);
		},
	});

	registerRoute(ctx, "dsh-print-screen health route", {
		kind: "exact",
		path: `${API_BASE}/health`,
		handler: (_req, res) => {
			sendJson(res, 200, {
				ok: true,
				plugin: name,
				platform: process.platform,
				helper: HELPER_SCRIPT,
				helperAlive: helper !== null && helper.dead !== true,
				powershell: process.platform === "win32",
			});
		},
	});

	registerRoute(ctx, "dsh-print-screen capture route", {
		kind: "exact",
		path: `${API_BASE}/capture`,
		handler: async (req, res) => {
			if (!isSameOrigin(req)) {
				sendJson(res, 403, { ok: false, code: "cross-origin", message: "已拒绝跨站请求" });
				return;
			}
			if (req.method !== "POST") {
				sendJson(res, 405, { ok: false, code: "method", message: "请用 POST" });
				return;
			}

			let body = {};
			try {
				body = await readJsonBody(req);
			} catch (error) {
				sendJson(res, 400, { ok: false, code: "bad-request", message: error.message });
				return;
			}

			const hotkeyId = normalizeHotkeyId(body.hotkeyId);
			if (body.hotkeyId !== undefined && hotkeyId === undefined) {
				sendJson(res, 400, { ok: false, code: "bad-request", message: "hotkeyId 格式非法" });
				return;
			}
			if (body.hotkeyDecline === true) {
				// 页面上没有可用 composer、或本页正在截图：报到但不参与竞争，让其他页面
				// 的请求可以立即完成仲裁，不必干等超时。
				if (hotkeyId !== undefined) {
					await requestHotkeyTurn(hotkeyId, parseHotkeyPriority(body), { decline: true });
				}
				if (!res.writableEnded && !res.destroyed) {
					res.writeHead(204, { "Cache-Control": "no-store" });
					res.end();
				}
				return;
			}
			if (hotkeyId !== undefined && !(await requestHotkeyTurn(hotkeyId, parseHotkeyPriority(body)))) {
				// 同一次广播中没有被选中的页面不是用户取消，也不是错误：静默忽略即可。
				if (!res.writableEnded && !res.destroyed) {
					res.writeHead(204, { "Cache-Control": "no-store" });
					res.end();
				}
				return;
			}
			if (captureInFlight) {
				sendJson(res, 409, { ok: false, code: "capture-in-progress", message: "已有截图任务正在进行" });
				return;
			}
			captureInFlight = true;
			try {
				const shot = await capture(
					{
						hide: body.hide !== false,
						delayMs: body.delayMs,
						selfTest: body.selfTest === true,
					},
					logger,
				);
				if (res.writableEnded || res.destroyed) return;
				if (shot.cancelled) {
					res.writeHead(204, { "Cache-Control": "no-store" });
					res.end();
					return;
				}
				// 另存一份：只有客户端显式给了 saveDir 才会写（SAVE_TO_SESSION=true 时才给）
				const savedPath = await saveToSession(shot.buffer, body.saveDir, body.fileName);
				// 记账不在这里做：截图成功 ≠ 图片进了对话。客户端插入成功后才会回调 /record，
				// 否则插入失败/用户放弃时会留下一条指向不存在对象的假记录。
				const sha = sha256Hex(shot.buffer);
				const headers = {
					"Content-Type": "image/png",
					"Content-Length": String(shot.buffer.length),
					"Cache-Control": "no-store",
					"X-Screenshot-Width": String(shot.width),
					"X-Screenshot-Height": String(shot.height),
					"X-Screenshot-Sha256": sha,
				};
				if (savedPath !== undefined) {
					// 路径里可能有中文，HTTP 头只能是 latin-1，用百分号编码
					headers["X-Screenshot-Saved"] = encodeURIComponent(savedPath);
				}
				if (Number.isInteger(shot.matched)) {
					// 5A：告诉客户端这次找到几个可隐藏的窗口。
					headers["X-Screenshot-Matched"] = String(shot.matched);
				}
				if (Number.isInteger(shot.hideFailed)) {
					// 找到窗口但隐藏失败时，按用户选择继续截图，同时明确告知失败数量。
					headers["X-Screenshot-Hide-Failed"] = String(shot.hideFailed);
				}
				res.writeHead(200, headers);
				res.end(shot.buffer);
				logger.info(
					`captured ${shot.width}x${shot.height} (${shot.buffer.length} bytes)` +
						(savedPath === undefined ? "" : `, saved to ${savedPath}`),
				);
			} catch (error) {
				logger.warn(`capture failed: ${error?.message ?? error}`);
				sendJson(res, 500, { ok: false, code: "capture-failed", message: error?.message ?? String(error) });
			} finally {
				captureInFlight = false;
			}
		},
	});

	// 记账回调：客户端确认图片真的进了消息之后才写 screenshots.json。
	// 这样账本里的每一条都对应一条能看见的附件，不会出现“记了但对象不存在”的假记录。
	registerRoute(ctx, "dsh-print-screen record route", {
		kind: "exact",
		path: `${API_BASE}/record`,
		handler: async (req, res) => {
			if (!isSameOrigin(req)) {
				sendJson(res, 403, { ok: false, code: "cross-origin", message: "已拒绝跨站请求" });
				return;
			}
			if (req.method !== "POST") {
				sendJson(res, 405, { ok: false, code: "method", message: "请用 POST" });
				return;
			}
			let body = {};
			try {
				body = await readJsonBody(req);
			} catch (error) {
				sendJson(res, 400, { ok: false, code: "bad-request", message: error.message });
				return;
			}

			const sha =
				typeof body.sha256 === "string" && /^[0-9a-f]{64}$/u.test(body.sha256) ? body.sha256 : undefined;
			if (sha === undefined) {
				sendJson(res, 400, { ok: false, code: "bad-request", message: "sha256 缺失或格式非法" });
				return;
			}
			if (body.inserted !== true) {
				// 没进消息就不记：账本只描述“这个对话里有哪些图”
				sendJson(res, 200, { ok: true, recorded: false, reason: "not-inserted" });
				return;
			}

			const sessionId = typeof body.sessionId === "string" && body.sessionId !== "" ? body.sessionId : undefined;
			const currentSessionDir = () => resolveSessionDir(ctx, sessionId);
			let sessionDir = currentSessionDir();
			const objectPath = join(dshHome(), "attachments", "v1", "objects", sha.slice(0, 2), sha);
			const present = await stat(objectPath).then(
				() => true,
				() => false,
			);
			const entry = {
				at: new Date().toISOString(),
				file:
					typeof body.fileName === "string" && SAFE_PNG_NAME.test(body.fileName) && !body.fileName.includes("..")
						? body.fileName
						: null,
				sha256: sha,
				bytes: Number.isFinite(body.bytes) ? body.bytes : null,
				width: Number.isFinite(body.width) ? body.width : null,
				height: Number.isFinite(body.height) ? body.height : null,
				sessionId: sessionId ?? null,
				title: resolveSessionTitle(ctx, sessionId) ?? null,
				// 附件库对象路径由哈希推算，但只有文件真的存在时才算事实
				object: present ? objectPath : null,
				objectPresent: present,
				// attached = 走了官方附件通道（确定进了消息）；pasted = 合成的粘贴事件（大概率进了）
				via: body.via === "attached" || body.via === "pasted" ? body.via : null,
			};
			let ledger;
			if (sessionDir === undefined) {
				logger.warn(`screenshot ledger not saved for session ${sessionId ?? "(missing)"}: session unavailable`);
			} else {
				// 写锁内再确认会话仍指向同一个目录，防止记账在途时会话被删除/搬走后，
				// 又把条目追加回刚清理过的旧账本；挪了就改写到新目录。
				const appendTo = (dir) =>
					appendShotIndex(dir, entry, logger, {
						validate: () => sameDirectory(currentSessionDir(), dir),
					});
				ledger = await appendTo(sessionDir);
				if (ledger?.ok === false && ledger.code === "target-changed") {
					const nextDir = currentSessionDir();
					sessionDir = nextDir;
					if (nextDir !== undefined) ledger = await appendTo(nextDir);
				}
			}
			const ledgerSaved = sessionDir !== undefined && ledger?.ok === true;
			if (sessionDir !== undefined && ledger?.ok === false) {
				logger.warn(`screenshot ledger not saved for session ${sessionId}: ${ledger.code ?? "ledger-failed"}`);
			}
			sendJson(res, 200, {
				ok: true,
				recorded: ledgerSaved,
				objectPresent: present,
				ledgerSaved,
				...(ledgerSaved ? {} : { reason: sessionDir === undefined ? "session-unavailable" : ledger?.code ?? "ledger-failed" }),
				...(sessionDir !== undefined && ledger?.ok === false ? { ledgerError: ledger.code ?? "ledger-failed" } : {}),
			});
		},
	});

	logger.info(`ready — routes POST ${API_BASE}/capture, POST ${API_BASE}/record, GET ${API_BASE}/health`);
}

/** 仅供测试注入一次真实广播（设置应响应页数并写 SSE）。 */
export const __test = { broadcastHotkey };
