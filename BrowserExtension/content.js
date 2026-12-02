(() => {
  const extensionAPI = globalThis.browser ?? globalThis.chrome;
  let activeSessionID = null;
  let contextImage = null;
  let errorToast = null;

  const firstURLFromSrcset = (srcset) => {
    if (!srcset) return "";
    const candidates = srcset.split(",").map((entry) => entry.trim().split(/\s+/)[0]).filter(Boolean);
    return candidates.at(-1) || "";
  };

  const backgroundURL = (element) => {
    let current = element;
    for (let depth = 0; current && depth < 5; depth += 1, current = current.parentElement) {
      const value = getComputedStyle(current).backgroundImage || "";
      const match = value.match(/url\(["']?(.*?)["']?\)/);
      if (match?.[1]) return match[1];
    }
    return "";
  };

  const suggestedName = (image, absoluteURL) => {
    const explicit = image?.alt || image?.getAttribute("title") || image?.getAttribute("aria-label");
    if (explicit?.trim()) return explicit.trim();
    try {
      const filename = decodeURIComponent(new URL(absoluteURL).pathname.split("/").filter(Boolean).at(-1) || "");
      if (filename) return filename.replace(/\.[a-z0-9]{2,5}$/i, "");
    } catch (_) {}
    return document.title || "网页图片";
  };

  const imageMetadata = (target) => {
    const element = target instanceof Element ? target : null;
    if (!element) return null;

    const image = element.closest("img") || element.querySelector?.("img");
    const source = image?.currentSrc
      || image?.src
      || image?.getAttribute("data-src")
      || image?.getAttribute("data-original")
      || firstURLFromSrcset(image?.getAttribute("data-srcset") || image?.srcset)
      || backgroundURL(element)
      || "";
    if (!source) return null;

    let absoluteURL;
    try { absoluteURL = new URL(source, document.baseURI).href; }
    catch (_) { return null; }

    const sessionID = globalThis.crypto?.randomUUID?.()
      || `${Date.now()}-${Math.random().toString(36).slice(2)}`;

    return {
      type: "imageDragStarted",
      imageURL: absoluteURL,
      sourceURL: location.href,
      pageTitle: document.title || "网页图片",
      suggestedName: suggestedName(image, absoluteURL),
      width: image?.naturalWidth || 0,
      height: image?.naturalHeight || 0,
      sessionID,
      timestamp: Date.now(),
      cursorScreenX: 0,
      cursorScreenY: 0
    };
  };

  const contextImageAtPoint = (event) => {
    const containsPoint = (element) => {
      const rect = element.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0
        && event.clientX >= rect.left && event.clientX < rect.right
        && event.clientY >= rect.top && event.clientY < rect.bottom;
    };
    // Bound the search to the clicked card and require the image to actually
    // cover the click. A text link beside a thumbnail must not collect it.
    let element = event.target instanceof Element ? event.target : null;
    for (let depth = 0; element && element !== document.body && depth < 6; depth += 1, element = element.parentElement) {
      const candidates = element.matches("img") ? [element] : element.querySelectorAll("img");
      for (const candidate of candidates) {
        if (containsPoint(candidate)) return imageMetadata(candidate);
      }
    }
    for (const candidate of document.elementsFromPoint(event.clientX, event.clientY)) {
      if (!containsPoint(candidate)) continue;
      // Only consider a real image or an element with its own CSS background,
      // never an arbitrary image elsewhere inside a page-sized container.
      if (candidate.matches("img") || /url\(/.test(getComputedStyle(candidate).backgroundImage || "")) {
        const metadata = imageMetadata(candidate);
        if (metadata) return metadata;
      }
    }
    return null;
  };

  document.addEventListener("contextmenu", (event) => {
    contextImage = contextImageAtPoint(event);
    if (contextImage) contextImage.linkURL = event.target.closest?.("a[href]")?.href;
  }, true);

  extensionAPI.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (message?.type === "getContextImage") {
      const matches = contextImage && Date.now() - contextImage.timestamp < 300_000
        && (!message.sourceURL || message.sourceURL === location.href)
        && (message.imageURL ? contextImage.imageURL === message.imageURL
          : message.linkURL && contextImage.linkURL === message.linkURL);
      sendResponse(matches ? contextImage : null);
    } else if (message?.type === "collectionError") {
      errorToast?.remove();
      const host = document.createElement("div");
      host.style.cssText = "position:fixed;right:20px;top:20px;z-index:2147483647";
      const shadow = host.attachShadow({ mode: "closed" });
      const notice = document.createElement("div");
      notice.setAttribute("role", "alert");
      notice.style.cssText = "max-width:340px;padding:16px 20px;background:#fff;color:#252525;border:1px solid #ddd;border-radius:10px;box-shadow:0 4px 24px #0003;font:14px/1.6 system-ui";
      notice.textContent = message.message;
      shadow.append(notice);
      (document.body || document.documentElement).append(host);
      errorToast = host;
      setTimeout(() => host.remove(), 8000);
      sendResponse({ ok: true });
    }
  });

  document.addEventListener("dragstart", (event) => {
    const metadata = imageMetadata(event.target);
    if (!metadata) return;
    metadata.cursorScreenX = event.screenX;
    metadata.cursorScreenY = event.screenY;
    activeSessionID = metadata.sessionID;

    try { if (event.dataTransfer) event.dataTransfer.effectAllowed = "copy"; } catch (_) {}
    // Safari normally publishes an image drag as a navigable URL as well as an
    // image. Remove those URL/text flavors so a long hover or a slightly missed
    // drop cannot navigate the source tab. The private metadata plus the
    // background-prefetched payload are sufficient for native collection.
    try { event.dataTransfer?.clearData("text/uri-list"); } catch (_) {}
    try { event.dataTransfer?.clearData("text/plain"); } catch (_) {}
    try { event.dataTransfer?.setData("application/x-eagle-replica", JSON.stringify(metadata)); } catch (_) {}

    Promise.resolve(extensionAPI.runtime.sendMessage(metadata)).catch(() => {});
  }, true);

  document.addEventListener("dragend", () => {
    if (!activeSessionID) return;
    const sessionID = activeSessionID;
    activeSessionID = null;
    Promise.resolve(extensionAPI.runtime.sendMessage({ type: "imageDragEnded", sessionID, timestamp: Date.now() })).catch(() => {});
  }, true);

  // The browser-triggered collector is a click-through overlay so Safari stays
  // frontmost even during a long hover. Prevent the underlying webpage from
  // treating the eventual release as a navigation, upload, or page-local drop.
  document.addEventListener("dragover", (event) => {
    if (activeSessionID) event.preventDefault();
  }, true);

  document.addEventListener("drop", (event) => {
    if (!activeSessionID) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    // A genuine drop is distinct from dragend (which also fires on Escape).
    // Supply an independent commit signal when macOS misses global mouse-up.
    Promise.resolve(extensionAPI.runtime.sendMessage({
      type: "imageDragDropped",
      sessionID: activeSessionID,
      timestamp: Date.now()
    })).catch(() => {});
  }, true);
})();
