const extensionAPI = globalThis.browser ?? globalThis.chrome;

const appBridgeOrigin = "http://127.0.0.1:49158";
const appBridgeToken = "inspiration-library-safari-extension-v1";

const collectionMenus = [
  { id: "collect-image", title: "添加到灵感库" },
  { id: "collect-image-to-folder", title: "添加到指定文件夹…" }
];

const registerCollectionMenus = async () => {
  await extensionAPI.contextMenus.removeAll();
  for (const item of collectionMenus) {
    // Sites such as Pinterest place a link over the image. Safari then reports
    // a link context without srcUrl; the page script resolves the image below it.
    extensionAPI.contextMenus.create({ ...item, contexts: ["image", "link"] });
  }
};
extensionAPI.runtime.onInstalled.addListener(() => registerCollectionMenus().catch(console.error));
extensionAPI.runtime.onStartup.addListener(() => registerCollectionMenus().catch(console.error));

const sendToFrame = (tabID, info, message) => extensionAPI.tabs.sendMessage(
  tabID, message, Number.isInteger(info.frameId) && info.frameId >= 0 ? { frameId: info.frameId } : undefined
);

const collectContextImage = async (info, tab) => {
  if (!collectionMenus.some((item) => item.id === info.menuItemId)) return;
  try {
    const details = tab?.id == null ? null : await sendToFrame(tab.id, info, {
      type: "getContextImage", imageURL: info.srcUrl, linkURL: info.linkUrl,
      sourceURL: info.frameUrl || info.pageUrl
    }).catch(() => null);
    const imageURL = info.srcUrl || details?.imageURL;
    if (!imageURL) {
      throw new Error("没有找到这处链接下的图片。请刷新网页后，右键图片中间再试；也可以打开大图后添加。");
    }
    if (!/^https?:/i.test(imageURL)) {
      throw new Error("这张图片没有可下载的网址，请先保存图片，再导入灵感库。");
    }
    const message = {
      type: "collectImage",
      imageURL,
      sourceURL: info.frameUrl || info.pageUrl || tab?.url,
      pageTitle: details?.pageTitle || tab?.title || "网页图片",
      suggestedName: details?.suggestedName || "网页图片",
      width: details?.width || 0,
      height: details?.height || 0,
      sessionID: crypto.randomUUID(),
      timestamp: Date.now(),
      chooseFolder: info.menuItemId === "collect-image-to-folder"
    };
    const response = await fetch(`${appBridgeOrigin}/collect`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Inspiration-Bridge": appBridgeToken },
      body: JSON.stringify(message),
      signal: AbortSignal.timeout(5000)
    }).catch(() => { throw new Error("无法连接灵感库，请先打开灵感库，再右键添加图片。"); });
    if (response.status === 409) throw new Error("请先完成或关闭灵感库当前的采集任务，再添加这张图片。");
    if (!response.ok) throw new Error("无法添加图片，请确认灵感库已更新到支持右键采集的版本。");
    // This acknowledges reception only. The native collector reports actual
    // import success/failure after the original and index have been saved.
    await extensionAPI.action.setBadgeText({ text: "" });
    await extensionAPI.action.setTitle({ title: "灵感库网页采集器" });
    await prefetchImageForApp(message).catch(() => false);
  } catch (error) {
    const message = error.message || String(error);
    await extensionAPI.action.setBadgeText({ text: "!" }).catch(() => {});
    await extensionAPI.action.setTitle({ title: message }).catch(() => {});
    if (tab?.id != null) {
      await sendToFrame(tab.id, info, { type: "collectionError", message }).catch(() => {});
    }
  }
};
extensionAPI.contextMenus.onClicked.addListener((info, tab) => {
  void collectContextImage(info, tab);
});

const postMessageToApp = (message) => fetch(`${appBridgeOrigin}/drag`, {
  method: "POST",
  headers: {
    "Content-Type": "application/json",
    "X-Inspiration-Bridge": appBridgeToken
  },
  body: JSON.stringify(message)
}).then((response) => response.ok);

const prefetchImageForApp = async (message) => {
  if (!message?.sessionID || !/^https?:/i.test(message.imageURL || "")) return false;
  const response = await fetch(message.imageURL, {
    credentials: "include",
    cache: "force-cache",
    referrer: message.sourceURL || undefined,
    referrerPolicy: "strict-origin-when-cross-origin"
  });
  if (!response.ok) throw new Error(`image fetch failed: ${response.status}`);

  const declaredSize = Number(response.headers.get("content-length") || 0);
  if (declaredSize > 80 * 1024 * 1024) throw new Error("image exceeds 80 MB");
  const payload = await response.arrayBuffer();
  if (!payload.byteLength || payload.byteLength > 80 * 1024 * 1024) throw new Error("invalid image payload size");

  const delivered = await fetch(`${appBridgeOrigin}/payload`, {
    method: "POST",
    headers: {
      "Content-Type": "application/octet-stream",
      "X-Inspiration-Bridge": appBridgeToken,
      "X-Inspiration-Session": message.sessionID,
      "X-Inspiration-Mime": response.headers.get("content-type") || "application/octet-stream"
    },
    body: payload
  });
  return delivered.ok;
};

extensionAPI.runtime.onMessage.addListener((message) => {
  if (!["imageDragStarted", "imageDragEnded", "imageDragDropped"].includes(message?.type)) return;
  return postMessageToApp(message)
    .then(async (ok) => {
      const payloadReady = ok && message.type === "imageDragStarted"
        ? await prefetchImageForApp(message).catch(() => false)
        : false;
      return { ok, payloadReady };
    })
    .catch((error) => ({ ok: false, error: String(error) }));
});
