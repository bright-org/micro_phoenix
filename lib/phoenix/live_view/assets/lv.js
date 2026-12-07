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

  function mergeDiff(target, diff) {
    for (var key in diff) {
      if (!Object.prototype.hasOwnProperty.call(diff, key)) continue;
      var value = diff[key];
      // The "c" components pool merges per cid so a diff touching one
      // component does not drop the other live_component subtrees. Each
      // cid's subtree is itself merged key-by-key: the server sends
      // partial component diffs without "s" when statics are unchanged.
      if (key === "c" && value && typeof value === "object") {
        if (!target["c"] || typeof target["c"] !== "object") target["c"] = {};
        for (var cid in value) {
          if (Object.prototype.hasOwnProperty.call(value, cid)) {
            if (target["c"][cid] && typeof target["c"][cid] === "object") {
              mergeDiff(target["c"][cid], value[cid]);
            } else {
              target["c"][cid] = value[cid];
            }
          }
        }
      } else if (value && typeof value === "object" && value["k"]) {
        mergeKeyed(target, key, value);
      } else {
        target[key] = value;
      }
    }
  }

  // Keyed comprehension merge (upstream Rendered.mergeKeyed): positional
  // element diffs, numeric entries move an element from an old position,
  // [old_idx, diff] moves with a diff, objects merge in place, and
  // positions at or past "kc" are dropped.
  function mergeKeyed(target, key, source) {
    var slot = target[key];
    if (
      !slot || typeof slot !== "object" || Array.isArray(slot) || !slot["k"] ||
      (source["s"] !== undefined && String(source["s"]) !== String(slot["s"]))
    ) {
      target[key] = source;
      return;
    }
    var keyed = slot["k"];
    var sourceKeyed = source["k"];
    var cloned = sourceKeyed["km"] ? JSON.parse(JSON.stringify(slot)) : null;
    for (var pos in sourceKeyed) {
      if (!Object.prototype.hasOwnProperty.call(sourceKeyed, pos)) continue;
      if (pos === "kc" || pos === "km") continue;
      var entry = sourceKeyed[pos];
      if (Array.isArray(entry)) {
        keyed[pos] = cloned["k"][entry[0]];
        mergeDiff(keyed[pos], entry[1]);
      } else if (typeof entry === "number") {
        keyed[pos] = cloned["k"][entry];
      } else if (entry && typeof entry === "object") {
        if (!keyed[pos] || typeof keyed[pos] !== "object") keyed[pos] = {};
        mergeDiff(keyed[pos], entry);
      }
    }
    var newCount = sourceKeyed["kc"];
    if (newCount < keyed["kc"]) {
      for (var i = newCount; i < keyed["kc"]; i++) delete keyed[String(i)];
    }
    keyed["kc"] = newCount;
  }

  // The server shares identical statics across a full render: each "s"
  // holds an integer position and the statics themselves appear once under
  // a root "p" pool (upstream @template). Resolve them back into arrays so
  // the local rendered tree keeps the plain shape renderTree expects.
  function resolveStatics(tree) {
    if (!tree || typeof tree !== "object" || Array.isArray(tree)) return;
    var pool = tree["p"] || {};
    (function walk(node) {
      if (!node || typeof node !== "object" || Array.isArray(node)) return;
      if (typeof node["s"] === "number" && pool[node["s"]]) {
        node["s"] = pool[node["s"]];
      }
      for (var key in node) {
        if (!Object.prototype.hasOwnProperty.call(node, key) || key === "p") continue;
        var value = node[key];
        if (value && typeof value === "object") walk(value);
      }
    })(tree);
    delete tree["p"];
  }

  function renderTree(rendered) {
    var statics = rendered["s"] || [];
    if (statics.length === 0) return "";
    var html = statics[0];
    for (var i = 0; i < statics.length - 1; i++) {
      var value = rendered[String(i)];
      // A numeric dynamic slot holds a component cid: render its subtree
      // from the "c" pool (components nest through their own "c").
      if (typeof value === "number") {
        var subtree = (rendered["c"] || {})[String(value)];
        value = subtree ? renderTree(subtree) : "";
      } else if (Array.isArray(value)) {
        // Flat (pre-keyed) comprehension fallback: literal strings and
        // component cids interleaved; resolve against this tree's "c" pool.
        value = value
          .map(function (part) {
            if (typeof part === "number") {
              var sub = (rendered["c"] || {})[String(part)];
              return sub ? renderTree(sub) : "";
            }
            return part === null || part === undefined ? "" : String(part);
          })
          .join("");
      } else if (value && typeof value === "object" && value["k"]) {
        // Keyed comprehension slot: shared element statics under "s",
        // positional element maps under "k" ("kc" = element count).
        value = renderKeyed(value, rendered["c"] || {});
      }
      html += value === null || value === undefined ? "" : String(value);
      html += statics[i + 1];
    }
    return html;
  }

  function renderKeyed(slot, cpool) {
    var statics = slot["s"] || [];
    var keyed = slot["k"];
    var count = keyed["kc"] || 0;
    var out = "";
    for (var i = 0; i < count; i++) {
      var element = keyed[String(i)] || {};
      var html = statics[0] || "";
      for (var j = 0; j < statics.length - 1; j++) {
        var value = element[String(j)];
        if (typeof value === "number") {
          var sub = cpool[String(value)];
          value = sub ? renderTree(sub) : "";
        }
        html += value === null || value === undefined ? "" : String(value);
        html += statics[j + 1];
      }
      out += html;
    }
    return out;
  }

  function captureFormState(root) {
    var state = { values: {}, active: null, selStart: null, selEnd: null };
    var fields = root.querySelectorAll("input[name], textarea[name], select[name]");
    for (var i = 0; i < fields.length; i++) {
      var field = fields[i];
      if (field.type === "checkbox") state.values[field.name] = field.checked ? "1" : "";
      else state.values[field.name] = field.value;
    }
    var active = document.activeElement;
    if (active && active !== document.body && root.contains(active)) {
      if (active.id) state.active = { by: "id", key: active.id };
      else if (active.name) state.active = { by: "name", key: active.name };
      try {
        state.selStart = active.selectionStart;
        state.selEnd = active.selectionEnd;
      } catch (e) {}
    }
    return state;
  }

  function restoreFormState(root, state) {
    var fields = root.querySelectorAll("input[name], textarea[name], select[name]");
    for (var i = 0; i < fields.length; i++) {
      var field = fields[i];
      if (!Object.prototype.hasOwnProperty.call(state.values, field.name)) continue;
      var value = state.values[field.name];
      if (field.type === "checkbox") field.checked = value === "1";
      else field.value = value;
    }
    if (!state.active) return;
    var el = null;
    if (state.active.by === "id") {
      var id = state.active.key;
      el = root.querySelector("#" + (window.CSS && CSS.escape ? CSS.escape(id) : id));
    } else {
      el = root.querySelector('[name="' + state.active.key + '"]');
    }
    if (!el) return;
    el.focus();
    if (state.selStart != null) {
      try {
        el.setSelectionRange(state.selStart, state.selEnd);
      } catch (e) {}
    }
  }

  function rerender(conn) {
    var state = captureFormState(conn.root);
    conn.root.innerHTML = renderTree(conn.rendered);
    restoreFormState(conn.root, state);
  }

  function handleMessage(conn, msg) {
    if (Object.prototype.toString.call(msg) !== "[object Array]" || msg[0] !== "1") return;
    if (msg[2] !== conn.topic) return;

    if (msg[3] === "diff") {
      if (conn.rendered && msg[4]) {
        resolveStatics(msg[4]);
        mergeDiff(conn.rendered, msg[4]);
        rerender(conn);
      }
      return;
    }

    var reply = msg[4];
    if (!reply || msg[3] !== "phx_reply") return;

    if (reply.status !== "ok") {
      console.warn("[lv] error reply on", msg[2], reply);
      return;
    }

    var payload = reply.response || {};
    if (payload.rendered) {
      resolveStatics(payload.rendered);
      conn.rendered = payload.rendered;
      rerender(conn);
    }
    var diff = payload.diff || (payload.response && payload.response.diff);
    if (diff && conn.rendered) {
      resolveStatics(diff);
      mergeDiff(conn.rendered, diff);
      rerender(conn);
    }
  }

  function randomToken() {
    var out = "";
    if (window.crypto && window.crypto.getRandomValues) {
      var buf = new Uint8Array(16);
      window.crypto.getRandomValues(buf);
      for (var i = 0; i < buf.length; i++) out += ("0" + buf[i].toString(16)).slice(-2);
    } else {
      for (var j = 0; j < 32; j++) out += Math.floor(Math.random() * 16).toString(16);
    }
    return out;
  }

  // A per-tab session token: the server restores our assigns with it after a
  // reconnect or a reload. sessionStorage is per-tab, so tabs stay separate.
  function sessionToken(root, topic) {
    var key = "lv-session:" + topic;
    try {
      var tok = window.sessionStorage.getItem(key);
      if (!tok) {
        tok = randomToken();
        window.sessionStorage.setItem(key, tok);
      }
      return tok;
    } catch (e) {
      if (!root.__lvToken) root.__lvToken = randomToken();
      return root.__lvToken;
    }
  }

  function connect(root) {
    var topic = "lv:" + window.location.pathname;
    var conn = { root: root, topic: topic, ws: null, joined: false, rendered: null };
    root.__lv = conn;

    var scheme = window.location.protocol === "https:" ? "wss://" : "ws://";
    var ws = new WebSocket(scheme + window.location.host + "/live");
    conn.ws = ws;

    ws.onopen = function () {
      send(conn, topic, "phx_join", { url: window.location.href, session: sessionToken(root, topic) });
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
    var payload = {
      type: "click",
      event: el.getAttribute("phx-click"),
      value: {},
    };
    // phx-target={@myself} renders the component's cid; forwarding it as
    // "target" routes the event to that live_component's handle_event/3.
    var target = el.getAttribute("phx-target");
    if (target) payload.target = target;
    send(conn, conn.topic, "event", payload);
  });

  function formValue(form, onlyName) {
    var data = new FormData(form);
    var value = {};

    data.forEach(function (fieldValue, key) {
      if (onlyName !== null && key !== onlyName) return;

      if (Object.prototype.hasOwnProperty.call(value, key)) {
        if (!Array.isArray(value[key])) value[key] = [value[key]];
        value[key].push(fieldValue);
      } else {
        value[key] = fieldValue;
      }
    });

    return value;
  }

  document.addEventListener("submit", function (ev) {
    var form = ev.target;
    if (!form || !form.matches || !form.matches("[phx-submit]")) return;

    var root = form.closest("[data-lv-root]");
    var conn = root && root.__lv;
    if (!conn || !conn.joined) return;

    ev.preventDefault();
    var payload = {
      type: "form",
      event: form.getAttribute("phx-submit"),
      value: formValue(form, null),
    };
    var submitTarget = form.getAttribute("phx-target");
    if (submitTarget) payload.target = submitTarget;
    send(conn, conn.topic, "event", payload);
  });

  document.addEventListener("input", function (ev) {
    var el = ev.target;
    if (!el || !el.closest || !el.name) return;

    var form = el.closest("form");
    if (!form) return;

    var onInput = el.matches("[phx-change]");
    var handler = onInput
      ? el.getAttribute("phx-change")
      : form.getAttribute("phx-change");
    if (!handler) return;

    var root = form.closest("[data-lv-root]");
    var conn = root && root.__lv;
    if (!conn || !conn.joined) return;

    send(conn, conn.topic, "event", {
      type: "form",
      event: handler,
      value: formValue(form, onInput ? el.name : null),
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
