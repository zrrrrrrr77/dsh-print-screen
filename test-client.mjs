import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("./client.js", import.meta.url), "utf8");

function makeElement(tag) {
	return {
		tagName: String(tag).toUpperCase(),
		style: {},
		dataset: {},
		children: [],
		id: "",
		className: "",
		textContent: "",
		appendChild(child) { this.children.push(child); return child; },
		append(...nodes) { this.children.push(...nodes); },
		remove() {},
		addEventListener() {},
		removeEventListener() {},
		setAttribute() {},
		closest: () => null,
		querySelector: () => null,
		getBoundingClientRect: () => ({ left: 0, top: 0, width: 100, height: 100 }),
		focus() {},
	};
}

const documentListeners = new Map();
const windowListeners = new Map();
const recordListener = (registry, type, listener) => {
	const list = registry.get(type) ?? [];
	list.push(listener);
	registry.set(type, list);
};
const removeListener = (registry, type, listener) => {
	const list = registry.get(type) ?? [];
	const index = list.indexOf(listener);
	if (index >= 0) list.splice(index, 1);
};

const document = {
	getElementById: () => null,
	querySelector: () => null,
	createElement: (tag) => makeElement(tag),
	addEventListener(type, listener) { recordListener(documentListeners, type, listener); },
	removeEventListener(type, listener) { removeListener(documentListeners, type, listener); },
	head: { appendChild() {} },
	body: { appendChild() {} },
};

const React = {
	useState: (initial) => [initial, () => {}],
	useEffect: () => {},
	useRef: () => ({ current: null }),
	createElement: (type, props, ...children) => ({ type, props, children }),
};

let definition;
const windowStub = {
	__ModuleLoader__: { load: (def) => { definition = def; } },
	addEventListener(type, listener) { recordListener(windowListeners, type, listener); },
	removeEventListener(type, listener) { removeListener(windowListeners, type, listener); },
};

const eventSources = [];
class EventSourceStub {
	constructor(url) {
		this.url = url;
		this.listeners = new Map();
		this.closed = false;
		eventSources.push(this);
	}
	addEventListener(type, listener) { recordListener(this.listeners, type, listener); }
	removeEventListener(type, listener) { removeListener(this.listeners, type, listener); }
	close() { this.closed = true; }
}

const context = {
	window: windowStub,
	document,
	EventSource: EventSourceStub,
	console,
	setTimeout,
	clearTimeout,
	fetch: async () => ({ ok: true, status: 200, blob: async () => ({ size: 1 }) }),
	navigator: { clipboard: { write: async () => {} } },
	DataTransfer: class { items = { add() {} }; },
	ClipboardEvent: class { constructor(type, init) { this.type = type; Object.assign(this, init); } },
	File: class { constructor(parts, name, options) { this.name = name; this.type = options?.type; } },
	ClipboardItem: class { constructor(items) { this.items = items; } },
	Element: class {},
};

vm.createContext(context);
vm.runInContext(source, context, { filename: "client.js" });

assert.ok(definition, "module loader received a definition");
assert.equal(definition.id, "dsh-print-screen");

const exports = definition.factory((name) => {
	if (name === "react") return React;
	throw new Error(`unexpected require: ${name}`);
});

assert.equal(exports.name, "dsh-print-screen");
assert.equal(JSON.stringify(exports.inject), JSON.stringify(["slots"]));
assert.equal(typeof exports.apply, "function");

// 快捷键：Ctrl+Alt+1 隐藏窗口，多按每个 Shift 就不隐藏
const { shortcutIntent } = exports.__test;
const base = { key: "1", code: "Digit1", ctrlKey: true, altKey: true, shiftKey: false, metaKey: false };
assert.deepEqual({ ...shortcutIntent(base) }, { hide: true });
assert.deepEqual({ ...shortcutIntent({ ...base, shiftKey: true }) }, { hide: false });
assert.equal(shortcutIntent({ ...base, ctrlKey: false }), null);
assert.equal(shortcutIntent({ ...base, altKey: false }), null);
assert.equal(shortcutIntent({ ...base, key: "2", code: "Digit2" }), null);
assert.equal(shortcutIntent({ ...base, metaKey: true }), null);
assert.equal(shortcutIntent({ ...base, defaultPrevented: true }), null);
// 只认物理键位；Shift+1 的 key 是 "!"，不再兼容
assert.deepEqual({ ...shortcutIntent({ ...base, code: "Digit1" }) }, { hide: true });
assert.deepEqual({ ...shortcutIntent({ ...base, key: "!", shiftKey: true, code: "Digit1" }) }, { hide: false });
assert.equal(shortcutIntent({ ...base, key: "!", shiftKey: true, code: undefined }), null);
assert.equal(shortcutIntent({ ...base, key: "!", shiftKey: true, ctrlKey: false }), null);

// 文件名是精确到秒的时间戳
const { timestampName } = exports.__test;
assert.match(timestampName(), /^screenshot-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.png$/);

// 0.4.0 的图片上传规则：普通会话上传，可继续的子代理会话随消息内联；
// 没有会话快照的旧版本保持原来的 true。
const { sessionAcceptsImageUploads } = exports.__test;
const withSubagent = (subagent) => ({
	sessions: { binding: () => ({ session: { getSnapshot: () => ({ subagent }) } }) },
});
assert.equal(sessionAcceptsImageUploads(withSubagent(null), "session-1"), true);
assert.equal(sessionAcceptsImageUploads(withSubagent({ address: {} }), "session-1"), false);
assert.equal(sessionAcceptsImageUploads({}, "session-1"), true);
assert.equal(sessionAcceptsImageUploads(undefined, "session-1"), true);
assert.equal(
	sessionAcceptsImageUploads({ sessions: { binding: () => { throw new Error("disposed"); } } }, "session-1"),
	true,
	"a failing session lookup must not break insertion",
);

// 5A：helper 的 matched 计数经响应头传给前端；0 是有效值，空/负数/非数字都不可用
const { parseMatchedHeader, parseHotkeyEventData, captureTargetNotice } = exports.__test;
assert.equal(parseMatchedHeader("0"), 0);
assert.equal(parseMatchedHeader("3"), 3);
for (const bad of [undefined, null, "", "-1", "abc", "1.5"]) {
	assert.equal(parseMatchedHeader(bad), undefined, `bad header ${String(bad)}`);
}

const hotkeyId = "123e4567-e89b-42d3-a456-426614174000";
assert.equal(parseHotkeyEventData(JSON.stringify({ id: hotkeyId })), hotkeyId);
assert.equal(parseHotkeyEventData(JSON.stringify({ id: hotkeyId.toUpperCase() })), hotkeyId);
for (const bad of ["", "{}", "not-json", JSON.stringify({ id: "same-for-everyone" })]) {
	assert.equal(parseHotkeyEventData(bad), undefined);
}
assert.equal(captureTargetNotice(true, { matched: 0, hideFailed: 0 }), "未找到可隐藏的 DSH 窗口，本次截图没有隐藏窗口画面");
assert.match(captureTargetNotice(true, { matched: 2, hideFailed: 2 }), /2 个 DSH 窗口未能隐藏/);
assert.equal(captureTargetNotice(true, { matched: 1, hideFailed: 0 }), "");
assert.equal(captureTargetNotice(false, { matched: 0, hideFailed: 1 }), "");

// 多页面热键仲裁：把页面焦点、最近激活时间和可见性编码成请求字段
const { hotkeyPriorityPayload } = exports.__test;
assert.deepEqual(
	{ ...hotkeyPriorityPayload({ focused: true, lastFocusAt: 1730000000123.9, visible: false }) },
	{ hotkeyFocused: true, hotkeyLastFocusAt: 1730000000123, hotkeyVisible: false },
);
assert.deepEqual(
	{ ...hotkeyPriorityPayload(undefined) },
	{ hotkeyFocused: false, hotkeyLastFocusAt: 0, hotkeyVisible: false },
);
assert.deepEqual(
	{ ...hotkeyPriorityPayload({ focused: "yes", lastFocusAt: Infinity, visible: 1 }) },
	{ hotkeyFocused: false, hotkeyLastFocusAt: 0, hotkeyVisible: false },
);
assert.deepEqual(
	{ ...hotkeyPriorityPayload({ focused: true, lastFocusAt: -5, visible: true }) },
	{ hotkeyFocused: true, hotkeyLastFocusAt: 0, hotkeyVisible: true },
);
assert.deepEqual(
	{ ...hotkeyPriorityPayload({ focused: true, lastFocusAt: Number.MAX_SAFE_INTEGER + 100, visible: true }) },
	{ hotkeyFocused: true, hotkeyLastFocusAt: Number.MAX_SAFE_INTEGER, hotkeyVisible: true },
);

// 会话选择：焦点 composer 优先，其次仍可见的活动会话；不能把图发进已卸载的旧会话。
const { chooseSessionId } = exports.__test;
const makeRoot = ({ visible = true, contains = () => false } = {}) => ({
	isConnected: visible,
	getClientRects: () => (visible ? [{}] : []),
	contains,
});
const focusedElement = {};
const mounts = new Map([
	["session-A", { root: makeRoot({ visible: false }) }],
	["session-B", { root: makeRoot({ visible: true, contains: (element) => element === focusedElement }) }],
]);
assert.equal(chooseSessionId(focusedElement, "session-A", mounts), "session-B", "focused composer wins");
assert.equal(chooseSessionId({}, "session-A", mounts), "session-B", "hidden old session must not be used");
assert.equal(chooseSessionId({}, "session-B", mounts), "session-B", "visible active session is used");
assert.equal(chooseSessionId({}, undefined, mounts), "session-B", "visible composer is the fallback");
assert.equal(chooseSessionId(document.body, "session-B", mounts), "session-B", "body focus falls back to a session");
const hiddenFocused = new Map([
	["session-A", { root: makeRoot({ visible: false, contains: (element) => element === focusedElement }) }],
	["session-B", { root: makeRoot({ visible: true }) }],
]);
assert.equal(chooseSessionId(focusedElement, "session-A", hiddenFocused), "session-B", "hidden old composer must not win just because it still holds focus");
const bothVisible = new Map([
	["session-A", { root: makeRoot({ visible: true }) }],
	["session-B", { root: makeRoot({ visible: true }) }],
]);
assert.equal(chooseSessionId({}, "session-A", bothVisible), "session-A", "visible active session stays active");
assert.equal(chooseSessionId({}, undefined, bothVisible), "session-B", "last visible composer is the fallback");
const hiddenOnly = new Map([["session-A", { root: makeRoot({ visible: false }) }]]);
assert.equal(chooseSessionId({}, "session-A", hiddenOnly), "session-A");
assert.equal(chooseSessionId({}, undefined, hiddenOnly), undefined, "no live session must not be reported");

// apply() 注册插槽
const registrations = [];
const effects = [];
const ctx = {
	effect(execute, label) {
		const dispose = execute();
		assert.equal(typeof dispose, "function", `effect ${label} must return a disposer`);
		effects.push({ label, dispose });
		return dispose;
	},
	slots: {
		inject(name, factory) {
			assert.equal(name, "conversation.input.left");
			factory();
		},
		register(options, component) {
			registrations.push({ options, component });
			return () => {};
		},
	},
};

exports.apply(ctx);

// 活动跟踪：焦点、指针和重新可见都会刷新最近激活时间，供多页面仲裁判断谁最可能是当前页
const { hotkeyPrioritySnapshot } = exports.__test;
const initialPriority = hotkeyPrioritySnapshot();
assert.equal(initialPriority.focused, false, "the stub has no document focus");
assert.equal(initialPriority.visible, true, "an undefined visibilityState is treated as visible");
assert.equal(initialPriority.lastFocusAt, 0, "no activity yet");

const beforeFocus = Date.now();
for (const listener of windowListeners.get("focus") ?? []) listener({ type: "focus" });
const afterFocusAt = hotkeyPrioritySnapshot().lastFocusAt;
assert.ok(afterFocusAt >= beforeFocus, "window focus must refresh lastFocusAt");
assert.ok(afterFocusAt <= Date.now(), "lastFocusAt must be a real timestamp");

await new Promise((resolve) => setTimeout(resolve, 5));
const beforePointer = hotkeyPrioritySnapshot().lastFocusAt;
const pointerTarget = Object.create(context.Element.prototype);
for (const listener of documentListeners.get("pointerdown") ?? []) listener({ target: pointerTarget });
assert.ok(hotkeyPrioritySnapshot().lastFocusAt > beforePointer, "pointerdown must refresh lastFocusAt");

document.visibilityState = "hidden";
assert.equal(hotkeyPrioritySnapshot().visible, false, "a hidden page must report visible=false");
await new Promise((resolve) => setTimeout(resolve, 5));
const beforeVisible = hotkeyPrioritySnapshot().lastFocusAt;
document.visibilityState = "visible";
for (const listener of documentListeners.get("visibilitychange") ?? []) listener({ type: "visibilitychange" });
assert.ok(hotkeyPrioritySnapshot().lastFocusAt > beforeVisible, "becoming visible must refresh lastFocusAt");
assert.equal(hotkeyPrioritySnapshot().visible, true);

document.hasFocus = () => true;
assert.equal(hotkeyPrioritySnapshot().focused, true, "document focus must be forwarded");
delete document.hasFocus;
delete document.visibilityState;

assert.equal(registrations.length, 1);
assert.equal(registrations[0].options.name, "conversation.input.left");
assert.equal(registrations[0].options.id, "screenshot");
assert.equal(typeof registrations[0].component, "function");

// 组件就是一个透明的剪刀按钮（没有背景、没有下拉箭头）
const { component } = registrations[0];
const props = { ...registrations[0].options.inject("session-1"), inputActions: { addAttachments: () => true } };
const tree = component(props);
assert.equal(tree.type, "button");
assert.equal(tree.props.type, "button");
assert.equal(tree.props.className, "dshs-btn");
assert.equal(tree.props["aria-label"], "截图");
assert.ok(!("aria-haspopup" in tree.props), "no dropdown any more");
const icon = tree.children[0];
assert.equal(typeof icon.type, "function", "scissors icon component");
assert.equal(icon.type({}).type, "svg", "scissors icon renders an svg");
assert.equal(icon.type({}).children.length, 4, "two circles + two blades");

// 客户端卸载/重载清理：关闭热键 SSE、移除全局监听，避免旧实例继续响应和新实例重复响应。
assert.equal(eventSources.length, 1);
assert.equal(eventSources[0].url, "/api/dsh-print-screen/events");
assert.equal(eventSources[0].closed, false);
assert.ok(effects.some((effect) => effect.label === "dsh-print-screen: DOM listeners and hotkey stream"));
assert.ok((documentListeners.get("pointerdown") ?? []).length > 0);
for (const effect of [...effects].reverse()) effect.dispose();
assert.equal(eventSources[0].closed, true, "hotkey EventSource must close on unload");
assert.equal((eventSources[0].listeners.get("hotkey") ?? []).length, 0, "hotkey listener must be removed on unload");
assert.equal((documentListeners.get("pointerdown") ?? []).length, 0);
assert.equal((documentListeners.get("focusin") ?? []).length, 0);
assert.equal((documentListeners.get("visibilitychange") ?? []).length, 0);
assert.equal((windowListeners.get("focus") ?? []).length, 0);
assert.equal((windowListeners.get("keydown") ?? []).length, 0);

console.log("ok — single scissors button, Shift and Ctrl+Alt+1 shortcuts");
