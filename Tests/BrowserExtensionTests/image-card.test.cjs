const { test } = require("node:test");
const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const path = require("node:path");

function content() {
  class Element {
    constructor(tag, rect = { left: 0, top: 0, right: 100, bottom: 100, width: 100, height: 100 }) {
      this.tag = tag; this.rect = rect; this.children = []; this.parentElement = null;
      this.backgroundImage = "none";
    }
    matches(tag) { return tag === this.tag || (tag === "a[href]" && this.tag === "a" && !!this.href); }
    closest(tag) { return this.matches(tag) ? this : this.parentElement?.closest(tag); }
    querySelectorAll(tag) { return this.children.flatMap((c) => [...(c.matches(tag) ? [c] : []), ...c.querySelectorAll(tag)]); }
    querySelector(tag) { return this.querySelectorAll(tag)[0]; }
    getBoundingClientRect() { return this.rect; }
    getAttribute() { return null; }
    add(child) { this.children.push(child); child.parentElement = this; return child; }
  }
  const body = new Element("body");
  const card = body.add(new Element("div"));
  const image = card.add(new Element("img"));
  Object.assign(image, { src: "https://images.test/card.png", alt: "实际图片", naturalWidth: 800, naturalHeight: 600 });
  const overlay = card.add(new Element("a"));
  overlay.href = "https://site.test/pin/123";
  const handlers = {};
  let receive;
  const page = {
    body, title: "页面", baseURI: "https://site.test/", elementsFromPoint: () => [overlay, card, body],
    addEventListener: (name, fn) => { handlers[name] = fn; }
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "../../BrowserExtension/content.js"), "utf8"), {
    Element, document: page, location: { href: page.baseURI }, URL, Date,
    getComputedStyle: (element) => ({ backgroundImage: element.backgroundImage }),
    browser: { runtime: { onMessage: { addListener: (fn) => { receive = fn; } } } }
  });
  const rightClick = (target = overlay, x = 50, y = 50) => handlers.contextmenu({ target, clientX: x, clientY: y });
  const metadata = (extra = {}) => {
    let result;
    receive({ type: "getContextImage", linkURL: overlay.href, sourceURL: page.baseURI, ...extra }, {}, (value) => { result = value; });
    return result;
  };
  return { image, overlay, card, body, rightClick, metadata, Element };
}

test("resolves image under a sibling link overlay, even with pointer-events none", () => {
  const page = content();
  page.rightClick();
  assert.equal(page.metadata().imageURL, page.image.src);
  assert.equal(page.metadata().suggestedName, "实际图片");
});

test("does not collect a neighboring thumbnail when clicking a text link", () => {
  const page = content();
  page.rightClick(page.overlay, 150, 150);
  assert.equal(page.metadata(), null);
});

test("a subsequent non-image click clears the previous image", () => {
  const page = content();
  page.rightClick();
  page.rightClick(page.body, 150, 150);
  assert.equal(page.metadata(), null);
});

test("does not return an image from another link or a navigated page", () => {
  const page = content();
  page.rightClick();
  assert.equal(page.metadata({ linkURL: "https://site.test/pin/456" }), null);
  assert.equal(page.metadata({ sourceURL: "https://site.test/another" }), null);
});
