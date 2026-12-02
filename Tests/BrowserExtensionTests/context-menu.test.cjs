const { test } = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");

function background({ status = 200, offline = false, noContentScript = false } = {}) {
  const events = {};
  const menus = [];
  const requests = [];
  const notices = [];
  const badges = [];
  const event = (name) => ({ addListener: (fn) => { events[name] = fn; } });
  const api = {
    runtime: { onInstalled: event("installed"), onStartup: event("startup"), onMessage: event("message") },
    contextMenus: {
      removeAll: async () => { menus.length = 0; },
      create: (item) => menus.push(item), onClicked: event("clicked")
    },
    action: { setBadgeText: async (value) => badges.push(value), setTitle: async () => {} },
    tabs: { sendMessage: async (id, message, options) => {
      notices.push({ id, message, options });
      if (noContentScript) throw new Error("No receiver");
      if (message.type === "getContextImage") return { imageURL: "https://images.test/photo.png", suggestedName: "图片名称", pageTitle: "来源页", width: 640, height: 480 };
    } }
  };
  const context = vm.createContext({
    browser: api, console, crypto: require("node:crypto").webcrypto, AbortSignal,
    fetch: async (url, options) => {
      requests.push({ url, options });
      if (offline) throw new Error("Connection refused");
      if (url.endsWith("/collect")) return { ok: status === 200, status };
      return { ok: true, headers: new Map([["content-type", "image/png"]]), arrayBuffer: async () => new Uint8Array([1, 2]).buffer };
    }
  });
  vm.runInContext(fs.readFileSync(path.join(__dirname, "../../BrowserExtension/background.js"), "utf8"), context);
  const click = async (menuItemId, extra = {}) => {
    context.clickInfo = { menuItemId, srcUrl: "https://images.test/photo.png", pageUrl: "https://site.test/page", frameId: 7, ...extra };
    context.clickTab = { id: 12, title: "备用标题" };
    await vm.runInContext("collectContextImage(clickInfo, clickTab)", context);
  };
  return { events, menus, requests, notices, badges, click };
}

test("registers image and linked-card menus on install and restart without duplicates", async () => {
  const app = background();
  await app.events.installed();
  await app.events.startup();
  assert.deepEqual(app.menus.map((m) => m.title), ["添加到灵感库", "添加到指定文件夹…"]);
  assert.ok(app.menus.every((m) => m.contexts.join(",") === "image,link"));
});

for (const [menu, chooseFolder] of [["collect-image", false], ["collect-image-to-folder", true]]) {
  test(`${menu} sends original URL, source metadata, destination mode and image payload`, async () => {
    const app = background();
    await app.click(menu);
    const message = JSON.parse(app.requests[0].options.body);
    assert.equal(message.chooseFolder, chooseFolder);
    assert.equal(message.imageURL, "https://images.test/photo.png");
    assert.equal(message.sourceURL, "https://site.test/page");
    assert.equal(message.suggestedName, "图片名称");
    assert.equal(app.notices[0].options.frameId, 7);
    assert.ok(app.requests.some((r) => r.url.endsWith("/payload") && r.options.headers["X-Inspiration-Session"] === message.sessionID));
  });
}

test("works when page script is unavailable using browser click metadata", async () => {
  const app = background({ noContentScript: true });
  await app.click("collect-image");
  assert.equal(JSON.parse(app.requests[0].options.body).pageTitle, "备用标题");
});

test("linked image cards use the underlying image, never the pin page URL", async () => {
  const app = background();
  await app.click("collect-image-to-folder", { srcUrl: undefined, linkUrl: "https://site.test/pin/123", frameId: -1 });
  const message = JSON.parse(app.requests[0].options.body);
  assert.equal(message.imageURL, "https://images.test/photo.png");
  assert.equal(message.chooseFolder, true);
  assert.equal(app.notices[0].options, undefined);
});

test("a link without a resolved image is not sent to the importer", async () => {
  const app = background({ noContentScript: true });
  await app.click("collect-image", { srcUrl: undefined, linkUrl: "https://site.test/article" });
  assert.equal(app.requests.length, 0);
  assert.equal(app.badges.at(-1).text, "!");
});

for (const [options, expected] of [[{ offline: true }, "先打开灵感库"], [{ status: 409 }, "当前的采集任务"], [{ status: 404 }, "更新"]]) {
  test(`reports ${JSON.stringify(options)} without reporting success or sending payload`, async () => {
    const app = background(options);
    await app.click("collect-image");
    assert.ok(app.notices.some((n) => n.message.type === "collectionError" && n.message.message.includes(expected)));
    assert.equal(app.badges.at(-1).text, "!");
    assert.equal(app.requests.length, 1);
  });
}

test("unsupported URLs give actionable feedback without contacting the bridge", async () => {
  const app = background();
  await app.click("collect-image", { srcUrl: "blob:https://site.test/id" });
  assert.equal(app.requests.length, 0);
  assert.ok(app.notices.at(-1).message.message.includes("先保存图片"));
});
