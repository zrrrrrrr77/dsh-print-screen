/**
 * dsh-print-screen 的 screenshots.json 追加逻辑。
 *
 * 与 dsh-destroyer 共用同一把按账本粒度的跨进程写锁：读—追加—写回全部在锁内完成，
 * 写回使用临时文件 + 原子重命名。损坏 JSON 或非数组文件绝不覆盖，只报告错误。
 */
import { readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { withScreenshotLedgerLock, writeFileAtomically } from "./screenshot-ledger-lock.js";

const LEDGER_FILE = "screenshots.json";
const ledgerQueues = new Map();

/**
 * 同一进程内先按账本路径排队（减少跨进程锁竞争），再在跨进程写锁内读—追加—原子写回。
 * 失败只影响账本追加，不影响已经插入消息的截图本体。
 */
export function appendShotIndex(dir, entry, logger, options = {}) {
	if (typeof dir !== "string" || dir === "") return Promise.resolve({ ok: true, skipped: true });
	const key = resolve(join(dir, LEDGER_FILE)).toLowerCase();
	const previous = ledgerQueues.get(key) ?? Promise.resolve();
	const current = previous
		.catch(() => undefined)
		.then(() => writeLedgerEntry(dir, entry, logger, options));
	const tail = current.catch(() => undefined);
	ledgerQueues.set(key, tail);
	void tail.then(() => {
		if (ledgerQueues.get(key) === tail) ledgerQueues.delete(key);
	});
	return current;
}

/**
 * options.validate 在写锁内、真正追加前调用：返回 false（或抛错）就放弃写入并返回
 * code=target-changed。dsh-print-screen 用它确认会话仍指向同一个目录，
 * 避免截图记账在途时会话被移动/删除，把条目追加回已经清理过的旧账本。
 */
export async function writeLedgerEntry(dir, entry, logger, options = {}) {
	const file = join(dir, LEDGER_FILE);
	try {
		return await withScreenshotLedgerLock(file, async () => {
			let original;
			try {
				original = await readFile(file);
			} catch (error) {
				if (error?.code !== "ENOENT") throw error;
			}
			let list = [];
			if (original !== undefined) {
				let parsed;
				try {
					parsed = JSON.parse(original.toString("utf8"));
				} catch {
					logger?.warn?.(`screenshot ledger is not valid JSON; left untouched: ${file}`);
					return { ok: false, code: "invalid-json" };
				}
				if (!Array.isArray(parsed)) {
					logger?.warn?.(`screenshot ledger is not a JSON array; left untouched: ${file}`);
					return { ok: false, code: "not-array" };
				}
				list = parsed;
			}
			if (typeof options.validate === "function") {
				let valid = false;
				try {
					valid = (await options.validate()) !== false;
				} catch {
					valid = false;
				}
				if (!valid) return { ok: false, code: "target-changed", skipped: true };
			}
			list.push(entry);
			await writeFileAtomically(file, `${JSON.stringify(list, null, 2)}\n`);
			return { ok: true, entries: list.length };
		}, { logger });
	} catch (error) {
		logger?.warn?.(`screenshot ledger write failed ${file}: ${error?.message ?? error}`);
		return { ok: false, code: error?.code ?? "ledger-write-failed", message: error?.message ?? String(error) };
	}
}
