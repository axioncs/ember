// ember control panel — injected into Steam's shell webview.
// Commands go through localStorage to the host agent (ember ui watch); the
// page never gets a shell, a file path or the CDP connection.
(function () {
	"use strict";
	var TOKEN = "__EMBER_TOKEN__";
	if (window.__emberPanelLoaded && window.__emberPanelToken === TOKEN) return "keep: already loaded";
	var staleButton = document.getElementById("ember-panel-button");
	if (staleButton) staleButton.remove();
	var staleOverlay = document.getElementById("ember-panel-overlay");
	if (staleOverlay) staleOverlay.remove();
	window.__emberPanelToken = TOKEN;
	window.__emberPanelLoaded = true;
	window.__emberData = window.__emberData || {};
	window.__emberPush = function (data) {
		if (!data || typeof data !== "object") return;
		window.__emberData = data;
		if (overlay) {
			var active = overlay.querySelector(".ember-tab.active");
			if (active && active.dataset.tab !== "config") select(active.dataset.tab);
		}
	};
	try {
		localStorage.removeItem("ember_queue");
		localStorage.removeItem("ember_results");
	} catch (e) {}

	var KEY = "__ember_panel";
	var seq = 0;
	var pending = {};
	var lang = (navigator.language || "en").toLowerCase().indexOf("pt") === 0 ? "pt" : "en";
	var L = {
		en: {
			panel: "ember", status: "Status", config: "Config", cloud: "Cloud saves",
			games: "Games", about: "About", close: "Close", refresh: "Refresh", save: "Save",
			gamesImport: "Import .lua / .zip", gamesRemove: "Remove",
			gamesEmpty: "No added games",
			saved: "Saved", failed: "Failed", conflicts: "Conflicts", gc: "Clean blobs",
			logs: "Save logs", check: "Check updates", channel: "Channel",
			installed: "Installed", latest: "Latest", theme: "Theme", loading: "Loading…",
			noData: "No data"
		},
		pt: {
			panel: "ember", status: "Estado", config: "Configuração", cloud: "Saves na nuvem",
			games: "Jogos", about: "Sobre", close: "Fechar", refresh: "Atualizar", save: "Salvar",
			gamesImport: "Importar .lua / .zip", gamesRemove: "Remover",
			gamesEmpty: "Nenhum jogo adicionado",
			saved: "Salvo", failed: "Falhou", conflicts: "Conflitos", gc: "Limpar blobs",
			logs: "Salvar logs", check: "Ver atualizações", channel: "Canal",
			installed: "Instalado", latest: "Mais recente", theme: "Tema", loading: "Carregando…",
			noData: "Sem dados"
		}
	}[lang];

	function t(key) { return L[key] || key; }

	function send(fn, extra) {
		return new Promise(function (resolve) {
			var id = TOKEN + ":" + (++seq);
			var q = [];
			try { q = JSON.parse(localStorage.getItem("ember_queue") || "[]"); } catch (e) {}
			var item = { id: id, token: localStorage.getItem("ember_host_token") || TOKEN, fn: fn };
			if (extra) for (var k in extra) item[k] = extra[k];
			q.push(item);
			localStorage.setItem("ember_queue", JSON.stringify(q));
			pending[id] = resolve;
			poll();
		});
	}

	function poll() {
		var m = {};
		try { m = JSON.parse(localStorage.getItem("ember_results") || "{}"); } catch (e) { return; }
		var changed = false;
		for (var id in pending) {
			if (m[id]) {
				var fn = pending[id];
				delete pending[id];
				delete m[id];
				changed = true;
				fn(m[id]);
			}
		}
		if (changed) localStorage.setItem("ember_results", JSON.stringify(m));
	}
	setInterval(poll, 250);

	function el(tag, cls, text) {
		var node = document.createElement(tag);
		if (cls) node.className = cls;
		if (text != null) node.textContent = text;
		return node;
	}

	function injectStyles() {
		if (document.getElementById("ember-panel-styles")) return;
		var style = el("style");
		style.id = "ember-panel-styles";
		style.textContent = [
			"#ember-panel-button{display:inline-flex;align-items:center;justify-content:center;min-width:18px;height:18px;margin-left:8px;padding:0 4px;",
			"border-radius:3px;background:transparent;color:#8f98a0;border:1px solid transparent;font:11px 'Motiva Sans',Arial,sans-serif;",
			"cursor:pointer;pointer-events:auto;z-index:9999;opacity:.85;-webkit-app-region:no-drag;user-select:none}",
			"#ember-panel-button:hover{background:rgba(255,255,255,.08);color:#c7d5e0;opacity:1}",
			"#ember-panel-overlay{position:fixed;inset:0;background:rgba(0,0,0,.55);display:flex;align-items:center;justify-content:center;",
			"z-index:100000;font:13px 'Motiva Sans',Arial,sans-serif;color:#c7d5e0}",
			".ember-win{width:900px;max-width:94vw;height:620px;max-height:88vh;background:#1b1f27;border:1px solid #3d4450;",
			"border-radius:4px;display:flex;flex-direction:column;box-shadow:0 12px 40px rgba(0,0,0,.6);overflow:hidden}",
			".ember-head{display:flex;align-items:center;justify-content:space-between;padding:10px 14px;background:#23262d;",
			"border-bottom:1px solid #3d4450}",
			".ember-head h2{margin:0;font-size:15px;font-weight:500;color:#fff}",
			".ember-close{background:none;border:none;color:#c7d5e0;font-size:18px;cursor:pointer}",
			".ember-body{display:flex;flex:1;min-height:0}",
			".ember-side{width:190px;background:#23262d;border-right:1px solid #3d4450;padding:10px 0}",
			".ember-tab{display:block;width:100%;text-align:left;background:none;border:none;color:#c7d5e0;",
			"padding:9px 16px;cursor:pointer;font:13px 'Motiva Sans',Arial,sans-serif}",
			".ember-tab:hover,.ember-tab.active{background:#2a2d34;color:#66c0f4}",
			".ember-main{flex:1;overflow:auto;padding:16px}",
			".ember-row{display:flex;justify-content:space-between;gap:12px;padding:6px 0;border-bottom:1px solid #2a2d34}",
			".ember-row .ok{color:#8bc34a}.ember-row .warn{color:#e5c15a}.ember-row .fail{color:#e04b4b}",
			".ember-field{display:flex;align-items:center;gap:10px;padding:6px 0}",
			".ember-field label{flex:1;color:#c7d5e0}",
			".ember-field input[type=text],.ember-field input[type=number],.ember-field select{background:#171a21;color:#c7d5e0;",
			"border:1px solid #3d4450;border-radius:2px;padding:4px 6px;min-width:180px}",
			".ember-btn{background:#2a6d9a;color:#fff;border:1px solid #3d8bbf;border-radius:2px;padding:5px 12px;",
			"cursor:pointer;font:12px 'Motiva Sans',Arial,sans-serif}",
			".ember-btn.secondary{background:#2a2d34;border-color:#3d4450;color:#c7d5e0}",
			".ember-pre{white-space:pre-wrap;background:#171a21;border:1px solid #2a2d34;padding:10px;border-radius:3px;",
			"max-height:320px;overflow:auto;font-family:monospace;font-size:12px}",
			".ember-note{color:#8f98a0;font-size:12px;margin:8px 0}",
			".ember-active{outline:2px solid #66c0f4;outline-offset:2px}"
		].join("");
		document.head.appendChild(style);
	}

	function findMenubar() {
		var nodes = document.querySelectorAll("div,span,button,a");
		for (var i = 0; i < nodes.length; i++) {
			var n = nodes[i];
			if (n.children.length < 4 || n.children.length > 12) continue;
			var texts = [], short = 0;
			for (var j = 0; j < n.children.length; j++) {
				var txt = (n.children[j].textContent || "").trim();
				if (txt.length > 0 && txt.length < 28) { short++; texts.push(txt); }
			}
			if (short >= 3 && texts.some(function (x) { return /^(steam|help|ajuda)$/i.test(x); })) return n;
		}
		return null;
	}

	function ensureButton() {
		if (document.getElementById("ember-panel-button")) return true;
		injectStyles();
		var bar = findMenubar();
		if (!bar) return false;
		var b = el("button", "", "e");
		b.id = "ember-panel-button";
		b.type = "button";
		b.setAttribute("aria-label", "Open ember control panel");
		b.addEventListener("click", open);
		bar.appendChild(b);
		return true;
	}

	var overlay = null;

	function close() {
		if (overlay) { overlay.remove(); overlay = null; }
		document.removeEventListener("keydown", onKey);
	}

	function onKey(ev) {
		if (ev.key === "Escape") { ev.preventDefault(); close(); }
	}

	function tabButton(name, label) {
		var b = el("button", "ember-tab", label);
		b.type = "button";
		b.dataset.tab = name;
		b.addEventListener("click", function () { select(name); });
		return b;
	}

	function select(name) {
		if (!overlay) return;
		overlay.querySelectorAll(".ember-tab").forEach(function (b) {
			b.classList.toggle("active", b.dataset.tab === name);
		});
		var main = overlay.querySelector(".ember-main");
		main.textContent = "";
		if (name === "status") renderStatus(main);
		else if (name === "config") renderConfig(main);
		else if (name === "games") renderGames(main);
		else if (name === "cloud") renderCloud(main);
		else renderAbout(main);
	}

	function open() {
		if (overlay) return;
		injectStyles();
		overlay = el("div");
		overlay.id = "ember-panel-overlay";
		overlay.setAttribute("role", "dialog");
		overlay.setAttribute("aria-label", "ember control panel");
		var win = el("div", "ember-win");
		var head = el("div", "ember-head");
		head.appendChild(el("h2", "", "ember"));
		var x = el("button", "ember-close", "✕");
		x.type = "button";
		x.setAttribute("aria-label", t("close"));
		x.addEventListener("click", close);
		head.appendChild(x);
		win.appendChild(head);
		var body = el("div", "ember-body");
		var side = el("div", "ember-side");
		side.appendChild(tabButton("status", t("status")));
		side.appendChild(tabButton("config", t("config")));
		side.appendChild(tabButton("games", t("games")));
		side.appendChild(tabButton("cloud", t("cloud")));
		side.appendChild(tabButton("about", t("about")));
		body.appendChild(side);
		body.appendChild(el("div", "ember-main"));
		win.appendChild(body);
		overlay.appendChild(win);
		overlay.addEventListener("click", function (ev) { if (ev.target === overlay) close(); });
		document.addEventListener("keydown", onKey);
		document.body.appendChild(overlay);
		select("status");
	}

	function paintStatus(main, d) {
		main.textContent = "";
		var toolbar = el("div", "ember-field");
		var refresh = el("button", "ember-btn secondary", t("refresh"));
		refresh.type = "button";
		refresh.addEventListener("click", function () { renderStatus(main); });
		toolbar.appendChild(refresh);
		main.appendChild(toolbar);
		main.appendChild(el("div", "ember-note",
			String(d.fails) + " failure(s), " + String(d.warns) + " warning(s)"));
		(d.checks || []).forEach(function (c) {
			var row = el("div", "ember-row");
			row.appendChild(el("span", "", c.label));
			var v = el("span", c.state === "fail" ? "fail" : c.state === "warn" ? "warn" : "ok",
				c.value + (c.state && c.state !== "info" ? " [" + c.state + "]" : ""));
			row.appendChild(v);
			main.appendChild(row);
		});
	}

	function renderStatus(main) {
		if (window.__emberData && window.__emberData.doctor) {
			paintStatus(main, window.__emberData.doctor);
			return;
		}
		main.appendChild(el("div", "ember-note", t("loading")));
		send("status").then(function (res) {
			if (res && res.doctor) paintStatus(main, res.doctor);
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", t("noData"))); }
		});
	}

	var CONFIG_FIELDS = [
		["Cloud", "bool"], ["CloudRemote", "text"], ["CloudFolder", "text"],
		["Achievements", "bool"], ["AutoUpdateApps", "bool"],
		["DisableFamilyShareLock", "bool"], ["DisableParentalRestrictions", "bool"],
		["Notifications", "bool"], ["LogLevel", "number"]
	];

	function paintConfig(main, cfg) {
		main.textContent = "";
		var inputs = {};
		CONFIG_FIELDS.forEach(function (spec) {
			var key = spec[0], kind = spec[1];
			var row = el("div", "ember-field");
			row.appendChild(el("label", "", key));
			var input;
			if (kind === "bool") {
				input = el("select");
				["yes", "no"].forEach(function (v) {
					var o = el("option", "", v); o.value = v; input.appendChild(o);
				});
				input.value = /^(yes|true|1)$/i.test(cfg[key] || "no") ? "yes" : "no";
			} else {
				input = el("input");
				input.type = kind === "number" ? "number" : "text";
				input.value = cfg[key] || "";
			}
			input.dataset.key = key;
			inputs[key] = input;
			row.appendChild(input);
			main.appendChild(row);
		});
		var bar = el("div", "ember-field");
		var save = el("button", "ember-btn", t("save"));
		save.type = "button";
		save.addEventListener("click", function () {
			var keys = Object.keys(inputs);
			var chain = Promise.resolve();
			keys.forEach(function (key) {
				chain = chain.then(function () {
					return send("config.set", { key: key, value: String(inputs[key].value) });
				});
			});
			chain.then(function () { bar.querySelector(".ember-result").textContent = t("saved"); });
		});
		var result = el("span", "ember-result ember-note", "");
		bar.appendChild(save);
		bar.appendChild(result);
		main.appendChild(bar);
		main.appendChild(el("div", "ember-note",
			"Changes are written to config.yaml; restart Wired Steam for keys the core reads at start."));
	}

	function renderConfig(main) {
		if (window.__emberData && window.__emberData.config) {
			paintConfig(main, window.__emberData.config);
			return;
		}
		main.appendChild(el("div", "ember-note", t("loading")));
		send("config.get").then(function (res) {
			if (res && res.config) paintConfig(main, res.config);
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", t("noData"))); }
		});
	}

	function textPanel(main, fn, label) {
		var out = el("pre", "ember-pre", t("loading"));
		send(fn).then(function (res) {
			out.textContent = (res && (res.text || res.error)) || t("noData");
		});
		main.appendChild(out);
	}

	function renderGames(main) {
		main.textContent = "";
		var bar = el("div", "ember-field");
		var input = el("input");
		input.type = "file";
		input.accept = ".lua,.zip";
		input.setAttribute("aria-label", t("gamesImport"));
		var status = el("span", "ember-note", "");
		bar.appendChild(el("label", "", t("gamesImport")));
		bar.appendChild(input);
		main.appendChild(bar);
		main.appendChild(status);
		var list = el("div");
		main.appendChild(list);

		function paint(games) {
			list.textContent = "";
			if (!games.length) {
				list.appendChild(el("div", "ember-note", t("gamesEmpty")));
				return;
			}
			games.forEach(function (g) {
				var row = el("div", "ember-row");
				row.appendChild(el("span", "", g.appid + "  " + g.script));
				var b = el("button", "ember-btn secondary", t("gamesRemove"));
				b.type = "button";
				b.addEventListener("click", function () {
					b.disabled = true;
					send("games.remove", { appid: g.appid }).then(function (r) {
						status.textContent = (r && r.text) || "removed";
						window.__emberData.games = null;
						setTimeout(load, 1500);
					});
				});
				row.appendChild(b);
				list.appendChild(row);
			});
		}

		function load() {
			var cached = window.__emberData && window.__emberData.games;
			if (cached) { paint(cached); return; }
			send("games.list").then(function (res) {
				paint((res && res.games) || []);
			});
		}

		input.addEventListener("change", function () {
			var f = input.files && input.files[0];
			if (!f) return;
			if (f.size > 8 * 1024 * 1024) {
				status.textContent = "file too large (8 MB)";
				return;
			}
			var fr = new FileReader();
			fr.onload = function () {
				var data = String(fr.result);
				var comma = data.indexOf(",");
				status.textContent = "importing " + f.name + "…";
				send("games.import", { name: f.name, data: comma >= 0 ? data.slice(comma + 1) : data })
					.then(function (r) {
						status.textContent = (r && r.text) || "imported";
						input.value = "";
						window.__emberData.games = null;
						setTimeout(load, 1500);
					});
			};
			fr.readAsDataURL(f);
		});

		load();
	}

	function renderCloud(main) {
		main.textContent = "";
		var bar = el("div", "ember-field");
		function button(label, fn) {
			var b = el("button", "ember-btn secondary", label);
			b.type = "button";
			b.addEventListener("click", function () { renderCloud(main); textPanel(main, fn); });
			return b;
		}
		bar.appendChild(button(t("refresh"), "cloud.status"));
		bar.appendChild(button(t("conflicts"), "cloud.conflicts"));
		bar.appendChild(button(t("gc"), "cloud.gc"));
		main.appendChild(bar);
		if (window.__emberData && window.__emberData.cloud) {
			var cached = el("pre", "ember-pre", window.__emberData.cloud);
			main.appendChild(cached);
		} else {
			textPanel(main, "cloud.status");
		}
	}

	function paintAbout(main, res) {
		main.textContent = "";
		[["channel", res.channel], ["installed", res.installed], ["latest", res.latest]].forEach(function (pair) {
			var row = el("div", "ember-row");
			row.appendChild(el("span", "", t(pair[0])));
			row.appendChild(el("span", pair[0] === "latest" && pair[1] && pair[1] !== res.installed ? "warn" : "ok",
				pair[1] || (pair[0] === "installed" ? "unknown" : "")));
			main.appendChild(row);
		});
		var bar = el("div", "ember-field");
		var logs = el("button", "ember-btn secondary", t("logs"));
		logs.type = "button";
		logs.addEventListener("click", function () { bar.querySelector(".ember-result").textContent = t("loading"); textPanel(main, "logs.save"); });
		bar.appendChild(logs);
		bar.appendChild(el("span", "ember-result ember-note", ""));
		main.appendChild(bar);

		var themeRow = el("div", "ember-field");
		themeRow.appendChild(el("label", "", t("theme")));
		var sel = el("select");
		var none = el("option", "", "default"); none.value = ""; sel.appendChild(none);
		themeRow.appendChild(sel);
		main.appendChild(themeRow);
		var style = document.getElementById("ember-theme");
		if (!style) {
			style = el("style"); style.id = "ember-theme"; document.head.appendChild(style);
		}
		sel.addEventListener("change", function () {
			if (!sel.value) { style.textContent = ""; return; }
			send("theme.get", { name: sel.value }).then(function (r) {
				if (r && r.ok) style.textContent = r.css || "";
			});
		});
		send("themes").then(function (r) {
			(r && r.themes || []).forEach(function (name) {
				var o = el("option", "", name); o.value = name; sel.appendChild(o);
			});
		});
	}

	function renderAbout(main) {
		var cached = window.__emberData;
		if (cached && cached.channel) {
			paintAbout(main, cached);
			return;
		}
		main.appendChild(el("div", "ember-note", t("loading")));
		send("update.check").then(function (res) {
			if (res) paintAbout(main, res);
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", t("noData"))); }
		});
	}

	// Steam's menubar handles pointer events before a child button sees them.
	// Capture at the document so the click is ours regardless.
	function captureButton(ev) {
		var button = document.getElementById("ember-panel-button");
		if (!button) return;
		// Steam can leave a transparent layer over the menubar, so the event
		// target is not always the button. Match by geometry instead.
		var r = button.getBoundingClientRect();
		if (ev.clientX < r.left - 2 || ev.clientX > r.right + 2 ||
			ev.clientY < r.top - 2 || ev.clientY > r.bottom + 2) return;
		ev.preventDefault();
		ev.stopPropagation();
		open();
	}
	document.addEventListener("pointerdown", captureButton, true);
	document.addEventListener("click", captureButton, true);

	// The button may be reconciled away by React; keep re-adding it.
	setInterval(ensureButton, 1500);
	ensureButton();

	return "ok: panel";
})();
