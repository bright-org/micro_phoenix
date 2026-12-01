(function () {
  "use strict";

  var HEARTBEAT_MS = 30000;
  var RECONNECT_MS = 2000;
  var ref = 0;

  function nextRef() {
    ref += 1;
    return String(ref);
  }

  function send(conn, topic, event, payload) {
    if (conn.ws && conn.ws.readyState === 1) {
      conn.ws.send(JSON.stringify(["1", nextRef(), topic, event, payload]));
    }
  }

  function collectRegions(root) {
    var comments = [];
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_COMMENT, null, false);
    var node;
    while ((node = walker.nextNode())) comments.push(node);

    var stack = [];
    var pairs = [];
    for (var i = 0; i < comments.length; i++) {
      var data = comments[i].data;
      if (/^\d+$/.test(data)) {
        stack.push({ index: parseInt(data, 10), open: comments[i] });
      } else if (/^\/\d+$/.test(data) && stack.length > 0) {
        var closeIndex = parseInt(data.slice(1), 10);
        if (stack[stack.length - 1].index === closeIndex) {
          pairs.push({ index: closeIndex, open: stack.pop().open, close: comments[i] });
        }
      }
    }
    return pairs;
  }

  function replaceRegion(open, close, value) {
    var html = value === null || value === undefined ? "" : String(value);
    var template = document.createElement("template");
    template.innerHTML = html;

    var parent = open.parentNode;
    if (!parent) return;

    var cursor = open.nextSibling;
    while (cursor && cursor !== close) {
      var next = cursor.nextSibling;
      parent.removeChild(cursor);
      cursor = next;
    }
    parent.insertBefore(template.content, close);
  }

  function applyDiff(root, diff) {
    if (!diff || Object.prototype.toString.call(diff) !== "[object Array]") return;

    var pairs = collectRegions(root);
    for (var index = 0; index < diff.length; index++) {
      var value = diff[index];
      if (value === null) continue;

      var replaced = false;
      for (var p = 0; p < pairs.length; p++) {
        var pair = pairs[p];
        if (pair.index === index && document.contains(pair.open)) {
          replaceRegion(pair.open, pair.close, value);
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        console.warn("[lv] no comment hole for dynamic index", index);
      }
    }
  }

  function handleMessage(conn, msg) {
    if (Object.prototype.toString.call(msg) !== "[object Array]" || msg[0] !== "1") return;
    var reply = msg[4];
    if (!reply || msg[3] !== "phx_reply") return;

    if (reply.status !== "ok") {
      console.warn("[lv] error reply on", msg[2], reply);
      return;
    }

    var payload = reply.response || {};
    var diff = payload.diff || (payload.response && payload.response.diff);
    if (diff) applyDiff(conn.root, diff);
  }

  function connect(root) {
    var topic = "lv:" + window.location.pathname;
    var conn = { root: root, topic: topic, ws: null, joined: false };
    root.__lv = conn;

    var scheme = window.location.protocol === "https:" ? "wss://" : "ws://";
    var ws = new WebSocket(scheme + window.location.host + "/live");
    conn.ws = ws;

    ws.onopen = function () {
      send(conn, topic, "phx_join", { url: window.location.href });
    };

    ws.onmessage = function (ev) {
      var msg;
      try {
        msg = JSON.parse(ev.data);
      } catch (e) {
        return;
      }
      if (msg[3] === "phx_reply" && !conn.joined) conn.joined = true;
      handleMessage(conn, msg);
    };

    ws.onclose = function () {
      conn.joined = false;
      setTimeout(function () {
        connect(root);
      }, RECONNECT_MS);
    };
  }

  document.addEventListener("click", function (ev) {
    var target = ev.target;
    if (!target || !target.closest) return;
    var el = target.closest("[phx-click]");
    if (!el) return;

    var root = el.closest("[data-lv-root]");
    var conn = root && root.__lv;
    if (!conn || !conn.joined) return;

    ev.preventDefault();
    send(conn, conn.topic, "event", {
      type: "click",
      event: el.getAttribute("phx-click"),
      value: {},
    });
  });

  setInterval(function () {
    var roots = document.querySelectorAll("[data-lv-root]");
    for (var i = 0; i < roots.length; i++) {
      var conn = roots[i].__lv;
      if (conn && conn.joined) send(conn, conn.topic, "heartbeat", {});
    }
  }, HEARTBEAT_MS);

  function start() {
    var roots = document.querySelectorAll("[data-lv-root]");
    for (var i = 0; i < roots.length; i++) connect(roots[i]);
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", start);
  } else {
    start();
  }
})();
