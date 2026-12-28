import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

if (process.platform !== "win32") {
	console.log("skip — helper lifecycle test requires Windows");
	process.exit(0);
}

const original = (await readFile(new URL("./helper.ps1", import.meta.url), "utf8"))
	.replace(/^\uFEFF/u, "")
	.replace(/\r\n/gu, "\n");
function replaceOnce(source, before, after) {
	assert.ok(source.includes(before), `instrumentation point missing: ${before.slice(0, 60)}`);
	return source.replace(before, after);
}

let instrumented = replaceOnce(
	original,
	"  $form = New-Object System.Windows.Forms.Form\n",
	"  $form = New-Object System.Windows.Forms.Form\n" +
		"  [Console]::Out.WriteLine(('probe create {0}' -f [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($form)))\n",
);
instrumented = replaceOnce(
	instrumented,
	"  $form = Ensure-Form\n  $preCovered = $false\n",
	"  $form = Ensure-Form\n" +
		"  [Console]::Out.WriteLine(('probe core {0}' -f [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($form)))\n" +
		"  $preCovered = $false\n",
);
instrumented = replaceOnce(
	instrumented,
	"  if ($null -ne $form) {\n    try { $form.Hide() } catch { }\n",
	"  if ($null -ne $form) {\n" +
		"    [Console]::Out.WriteLine(('probe dispose {0}' -f [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($form)))\n" +
		"    try { $form.Hide() } catch { }\n",
);

const dir = await mkdtemp(join(tmpdir(), "dsh-shot-lifecycle-"));
try {
	const helperPath = join(dir, "helper.ps1");
	await writeFile(helperPath, `\ufeff${instrumented}`, "utf8");
	const b64 = (value) => Buffer.from(value, "utf8").toString("base64");
	const commands = [];
	for (const id of [1, 2]) {
		commands.push(`${id}|0|0|${b64(join(dir, `shot-${id}.png`))}||1`);
	}
	commands.push(`3|1|0|${b64(join(dir, "shot-3.png"))}|${b64("DSHTestNoSuchProcess_7f3a91")}|1`);
	commands.push("exit");

	const child = spawn(
		"powershell.exe",
		["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", helperPath],
		{ stdio: ["pipe", "pipe", "pipe"], windowsHide: true },
	);
	let stdout = "";
	let stderr = "";
	child.stdout.on("data", (chunk) => { stdout += chunk.toString("utf8"); });
	child.stderr.on("data", (chunk) => { stderr += chunk.toString("utf8"); });
	const timer = setTimeout(() => child.kill(), 30_000);
	const exitCode = await new Promise((resolve, reject) => {
		child.on("error", reject);
		child.on("close", resolve);
		child.stdin.end(`${commands.join("\n")}\n`);
	}).finally(() => clearTimeout(timer));
	assert.equal(exitCode, 0, stderr);
	assert.equal(stderr, "");
	stdout = stdout.replace(/\r/gu, "");

	const creates = [...stdout.matchAll(/^probe create (\d+)$/gm)].map((match) => match[1]);
	const cores = [...stdout.matchAll(/^probe core (\d+)$/gm)].map((match) => match[1]);
	assert.equal(creates.length, 4, stdout);
	assert.equal(cores.length, 3, stdout);
	assert.notEqual(cores[0], creates[0], "first request must not reuse the warm-up form");
	for (let index = 0; index < cores.length; index += 1) {
		assert.equal(cores[index], creates[index + 1], `request ${index + 1} must own a fresh form`);
	}
	assert.ok(stdout.split(/\r?\n/u).includes("3|ok|0|0"), stdout);
	console.log("ok — warm-up form disposed; every request gets a fresh form; matched/hideFailed reply is real");
} finally {
	await rm(dir, { recursive: true, force: true });
}
