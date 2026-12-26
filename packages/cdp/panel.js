(function () {
	"use strict";
	var TOKEN = "__EMBER_TOKEN__";
	if (window.__emberPanelLoaded && window.__emberPanelToken === TOKEN) return "keep: already loaded";
	if (window.__emberPanelCleanup) {
		try { window.__emberPanelCleanup(); } catch (e) {}
		window.__emberPanelCleanup = null;
	}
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
			var focusInside = overlay.contains(document.activeElement);
			if (!focusInside && !importState && !confirmingRemove && currentTab !== "config" &&
				!(currentTab === "cloud" && cloudView !== "status")) {
				var mainEl = overlay.querySelector(".ember-main");
				var scrollTop = mainEl ? mainEl.scrollTop : 0;
				select(currentTab);
				if (mainEl) mainEl.scrollTop = scrollTop;
			}
		}
	};
	try {
		localStorage.removeItem("ember_queue");
		localStorage.removeItem("ember_results");
	} catch (e) {}

	var seq = 0;
	var pending = {};
	var overlay = null;
	var currentTab = "status";
	var headTitle = null;
	var liveRegion = null;
	var prevFocus = null;
	var importState = null;
	var confirmingRemove = null;
	var cloudView = "status";
	var lang = (navigator.language || "en").toLowerCase().indexOf("pt") === 0 ? "pt" : "en";
	var L = {
		en: {
			panel: "ember", status: "Status", config: "Config", cloud: "Cloud saves",
			games: "Games", about: "About", close: "Close", refresh: "Refresh", save: "Save",
			gamesImport: "Import .lua / .zip", gamesRemove: "Remove", gamesEmpty: "No added games",
			saved: "Saved", failed: "Failed", conflicts: "Conflicts", gc: "Clean blobs",
			logs: "Save logs", check: "Check updates", channel: "Channel",
			installed: "Installed", latest: "Latest", latestStable: "Latest stable", latestBeta: "Latest beta",
			theme: "Theme", loading: "Loading…", noData: "No data",
			store: "Store", cancel: "Cancel", resume: "Resume",
			restartNeeded: "Applies on restart",
			cfgCloud: "Cloud sync", cfgBehaviour: "Behaviour", cfgDiag: "Diagnostics",
			saving: "Saving…", noChanges: "No changes",
			removeQuestion: "Remove this game?",
			removeListed: "Remove listed blobs", dryRun: "Dry run — nothing removed yet.",
			channelNote: "The channel is set by programs.ember.channel in your NixOS config; rebuild to switch.",
			importing: "Importing", importProgress: "Import progress",
			appsPins: "app(s), pin(s)",
			saves: "Saves", backup: "Backup", push: "Push", pull: "Pull", preview: "Preview", history: "History",
			reviewTitle: "Sync review", dirPush: "this machine → remote", dirPull: "remote → this machine",
			pushCopies: "files to upload", pullCopies: "files to download", delCount: "files to delete",
			delRemoteWarn: "DANGER — this sync deletes these files on the remote:",
			delLocalWarn: "DANGER — this sync deletes these local files:",
			confirmSync: "Confirm and sync", continueBtn: "Continue",
			planChanged: "The sync plan changed since the review — review the updated plan below.",
			opCancelled: "Cancelled",
			scanning: "Scanning for saves…", noSaves: "No saves detected",
			restore: "Restore", restoreQuestion: "Restore this title?",
			snapshotNote: "Current saves are copied to ludusavi-pre-restore first."
		},
		pt: {
			panel: "ember", status: "Estado", config: "Configuração", cloud: "Saves na nuvem",
			games: "Jogos", about: "Sobre", close: "Fechar", refresh: "Atualizar", save: "Salvar",
			gamesImport: "Importar .lua / .zip", gamesRemove: "Remover", gamesEmpty: "Nenhum jogo adicionado",
			saved: "Salvo", failed: "Falhou", conflicts: "Conflitos", gc: "Limpar blobs",
			logs: "Salvar logs", check: "Ver atualizações", channel: "Canal",
			installed: "Instalado", latest: "Mais recente", latestStable: "Estável mais recente", latestBeta: "Beta mais recente",
			theme: "Tema", loading: "Carregando…", noData: "Sem dados",
			store: "Loja", cancel: "Cancelar", resume: "Continuar",
			restartNeeded: "Aplica ao reiniciar",
			cfgCloud: "Sincronização na nuvem", cfgBehaviour: "Comportamento", cfgDiag: "Diagnóstico",
			saving: "Salvando…", noChanges: "Sem alterações",
			removeQuestion: "Remover este jogo?",
			removeListed: "Remover blobs listados", dryRun: "Simulação — nada removido ainda.",
			channelNote: "O canal é definido por programs.ember.channel na configuração NixOS; reconstrua para trocar.",
			importing: "Importando", importProgress: "Progresso da importação",
			appsPins: "app(s), pin(s)",
			saves: "Salvas", backup: "Fazer cópia", push: "Enviar", pull: "Baixar", preview: "Prévia", history: "Histórico",
			reviewTitle: "Revisão da sincronização", dirPush: "desta máquina → remoto", dirPull: "do remoto → desta máquina",
			pushCopies: "arquivos para enviar", pullCopies: "arquivos para baixar", delCount: "arquivos para apagar",
			delRemoteWarn: "PERIGO — esta sincronização apaga estes arquivos no remoto:",
			delLocalWarn: "PERIGO — esta sincronização apaga estes arquivos locais:",
			confirmSync: "Confirmar e sincronizar", continueBtn: "Continuar",
			planChanged: "O plano de sincronização mudou desde a revisão — revise o plano atualizado abaixo.",
			opCancelled: "Cancelado",
			scanning: "Procurando saves…", noSaves: "Nenhum save detectado",
			restore: "Restaurar", restoreQuestion: "Restaurar este jogo?",
			snapshotNote: "Os saves atuais serão copiados para ludusavi-pre-restore antes."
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
			var longOp = /^(saves\.|cloud\.(push|pull)|games\.import\.)/.test(fn) || /Preview$/.test(fn) || /Execute$/.test(fn);
			setTimeout(function () {
				if (!pending[id]) return;
				delete pending[id];
				try {
					var rest = JSON.parse(localStorage.getItem("ember_queue") || "[]").filter(function (it) { return it.id !== id; });
					localStorage.setItem("ember_queue", JSON.stringify(rest));
				} catch (e) {}
				resolve({ ok: false, text: "ember host did not answer in time - try again" });
			}, longOp ? 900000 : 45000);
			poll();
		});
	}

	function poll() {
		var hasPending = false;
		for (var p in pending) { hasPending = true; break; }
		if (!hasPending) return;
		var m = {};
		try { m = JSON.parse(localStorage.getItem("ember_results") || "{}"); } catch (e) { return; }
		var changed = false;
		for (var id in pending) {
			if (m[id]) {
				var fn = pending[id];
				var value = m[id];
				delete pending[id];
				delete m[id];
				changed = true;
				fn(value);
			}
		}
		if (changed) localStorage.setItem("ember_results", JSON.stringify(m));
	}
	var pollTimer = setInterval(poll, 250);

	function announce(msg) {
		if (!liveRegion) return;
		liveRegion.textContent = "";
		liveRegion.textContent = msg;
	}

	function el(tag, cls, text) {
		var node = document.createElement(tag);
		if (cls) node.className = cls;
		if (text != null) node.textContent = text;
		return node;
	}

	var ICONS = {
		status: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><polyline points="1,8 5,8 7,3 9,13 11,8 15,8" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/></svg>',
		config: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><circle cx="8" cy="8" r="2.2" fill="currentColor"/><path d="M8 1v3M8 12v3M1 8h3M12 8h3M3 3l2 2M11 11l2 2M13 3l-2 2M5 11l-2 2" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>',
		games: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><rect x="1" y="4" width="14" height="9" rx="4" fill="none" stroke="currentColor" stroke-width="1.4"/><circle cx="5.5" cy="8.5" r="1.1" fill="currentColor"/><path d="M11 7v3M9.5 8.5h3" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>',
		cloud: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path d="M4.5 13a3 3 0 0 1-.4-5.97A4.5 4.5 0 0 1 12.8 6 3.2 3.2 0 0 1 12 13z" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/></svg>',
		saves: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path d="M3 2.5h8.5L13.5 4.5V13.5H3z" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"/><rect x="5.5" y="9" width="5" height="4.5" fill="none" stroke="currentColor" stroke-width="1.3"/><rect x="5.5" y="2.5" width="4" height="3" fill="currentColor" opacity=".7"/></svg>',
		about: '<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><circle cx="8" cy="8" r="6.5" fill="none" stroke="currentColor" stroke-width="1.4"/><circle cx="8" cy="5" r="1.1" fill="currentColor"/><path d="M8 7.5V11" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>'
	};

	function icon(name) {
		var span = el("span", "ember-ico");
		span.innerHTML = ICONS[name] || "";
		return span;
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
			"#ember-panel-overlay :focus-visible{outline:2px solid #66c0f4;outline-offset:1px}",
			".ember-win{width:920px;max-width:94vw;height:640px;max-height:88vh;background:#1b1f27;border:1px solid #3d4450;",
			"border-radius:4px;display:flex;flex-direction:column;box-shadow:0 12px 40px rgba(0,0,0,.6);overflow:hidden;transition:opacity .12s ease}",
			".ember-head{display:flex;align-items:center;justify-content:space-between;padding:10px 14px;background:#23262d;border-bottom:1px solid #3d4450}",
			".ember-head h2{margin:0;font-size:15px;font-weight:500;color:#fff}",
			".ember-close{background:none;border:none;color:#c7d5e0;font-size:18px;cursor:pointer;padding:2px 8px}",
			".ember-body{display:flex;flex:1;min-height:0}",
			".ember-side{width:200px;flex:none;background:#23262d;border-right:1px solid #3d4450;padding:10px 0;display:flex;flex-direction:column}",
			".ember-tab{display:flex;align-items:center;gap:10px;width:100%;text-align:left;background:none;border:none;color:#c7d5e0;",
			"padding:9px 16px;cursor:pointer;font:13px 'Motiva Sans',Arial,sans-serif}",
			".ember-tab .ember-ico{display:inline-flex;flex:none}",
			".ember-tab:hover{background:#2a2d34}",
			".ember-tab.active{background:#2a2d34;color:#66c0f4;box-shadow:inset 2px 0 0 #66c0f4}",
			".ember-main{flex:1;min-width:0;overflow:auto;padding:16px 20px}",
			".ember-main h3{margin:18px 0 6px;font-size:12px;font-weight:600;letter-spacing:.06em;text-transform:uppercase;color:#8f98a0}",
			".ember-main h3:first-child{margin-top:0}",
			".ember-row{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:6px 0;border-bottom:1px solid #2a2d34}",
			".ember-row .ok{color:#8bc34a}.ember-row .warn{color:#e5c15a}.ember-row .fail{color:#e04b4b}",
			".ember-pill{font-size:10px;font-weight:700;letter-spacing:.05em;text-transform:uppercase;padding:2px 7px;border-radius:8px;background:#2a2d34;color:#8f98a0;flex:none;margin-left:8px}",
			".ember-pill.ok{color:#8bc34a}.ember-pill.warn{color:#e5c15a}.ember-pill.fail{color:#e04b4b}",
			".ember-field{display:flex;align-items:flex-start;gap:12px;padding:7px 0;border-bottom:1px solid #22262e}",
			".ember-field .ember-ftext{flex:1;min-width:0}",
			".ember-field label{display:block;color:#fff}",
			".ember-help{color:#8f98a0;font-size:12px;margin-top:2px}",
			".ember-restart{color:#e5c15a;font-size:11px;margin-top:2px}",
			".ember-field input[type=text],.ember-field input[type=number],.ember-field select{background:#171a21;color:#c7d5e0;",
			"border:1px solid #3d4450;border-radius:2px;padding:5px 7px;min-width:200px;font:13px 'Motiva Sans',Arial,sans-serif}",
			".ember-field input[type=file]{color:#c7d5e0;font:12px 'Motiva Sans',Arial,sans-serif}",
			".ember-field input[type=checkbox]{width:18px;height:18px;accent-color:#2a6d9a;margin-top:2px}",
			".ember-btn{background:#2a6d9a;color:#fff;border:1px solid #3d8bbf;border-radius:2px;padding:5px 12px;",
			"cursor:pointer;font:12px 'Motiva Sans',Arial,sans-serif;flex:none}",
			".ember-btn.secondary{background:#2a2d34;border-color:#3d4450;color:#c7d5e0}",
			".ember-btn.danger{background:#3d2222;border-color:#8a3a3a;color:#f0b0b0}",
			".ember-btn:disabled{opacity:.45;cursor:default}",
			".ember-pre{white-space:pre-wrap;background:#171a21;border:1px solid #2a2d34;padding:10px;border-radius:3px;",
			"max-height:380px;overflow:auto;font-family:monospace;font-size:12px;margin:8px 0}",
			".ember-note{color:#8f98a0;font-size:12px;margin:8px 0}",
			".ember-result.ok{color:#8bc34a}.ember-result.fail{color:#e04b4b}",
			".ember-pre.fail{border-color:#8a3a3a;color:#f0b0b0}",
			".ember-progress{height:10px;background:#171a21;border:1px solid #3d4450;border-radius:5px;overflow:hidden;margin:8px 0 4px}",
			".ember-bar{height:100%;width:0%;background:#66c0f4;transition:width .15s ease}",
			".ember-confirm{display:flex;align-items:center;gap:8px;background:#2a2118;border:1px solid #6d5426;",
			"border-radius:3px;padding:8px 10px;margin:6px 0}",
			".ember-game .ember-id{font-weight:600;color:#fff;margin-right:8px}",
			".ember-game .ember-counts{color:#8f98a0;font-size:12px;margin-right:10px}",
			".ember-game a{color:#66c0f4;text-decoration:none;margin-right:10px}",
			".ember-game a:hover{text-decoration:underline}",
			".ember-sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}",
			"@media (max-width:700px){.ember-body{flex-direction:column}.ember-side{width:auto;flex-direction:row;flex-wrap:wrap;",
			"border-right:none;border-bottom:1px solid #3d4450;padding:6px}.ember-tab{width:auto;flex:1;padding:8px 10px}}",
			"@media (prefers-reduced-motion: reduce){#ember-panel-overlay *{transition:none !important;animation:none !important}}"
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

	function close() {
		if (overlay) { overlay.remove(); overlay = null; }
		document.removeEventListener("keydown", onKey, true);
		if (prevFocus && document.contains(prevFocus)) {
			try { prevFocus.focus(); } catch (e) {}
		}
		prevFocus = null;
	}

	function focusables() {
		var list = Array.prototype.slice.call(overlay.querySelectorAll(
			"button:not([disabled]),input:not([disabled]),select:not([disabled]),a[href]"));
		return list.filter(function (n) { return n.offsetParent !== null || n === document.activeElement; });
	}

	function onKey(ev) {
		if (!overlay) return;
		if (ev.key === "Escape") { ev.preventDefault(); close(); return; }
		if (ev.key === "Tab") {
			var list = focusables();
			if (!list.length) return;
			var first = list[0], last = list[list.length - 1];
			if (ev.shiftKey && document.activeElement === first) {
				ev.preventDefault();
				last.focus();
			} else if (!ev.shiftKey && document.activeElement === last) {
				ev.preventDefault();
				first.focus();
			}
			return;
		}
		if ((ev.key === "ArrowDown" || ev.key === "ArrowUp") &&
			document.activeElement && document.activeElement.classList &&
			document.activeElement.classList.contains("ember-tab")) {
			ev.preventDefault();
			var tabs = Array.prototype.slice.call(overlay.querySelectorAll(".ember-tab"));
			var i = tabs.indexOf(document.activeElement);
			var next = ev.key === "ArrowDown"
				? tabs[(i + 1) % tabs.length]
				: tabs[(i - 1 + tabs.length) % tabs.length];
			if (next) { select(next.dataset.tab); next.focus(); }
		}
	}

	function tabButton(name, label) {
		var b = el("button", "ember-tab");
		b.type = "button";
		b.dataset.tab = name;
		b.setAttribute("role", "tab");
		b.setAttribute("aria-selected", "false");
		b.appendChild(icon(name));
		b.appendChild(el("span", "", label));
		b.addEventListener("click", function () { select(name); });
		return b;
	}

	var TAB_LABELS = { status: "status", config: "config", games: "games", cloud: "cloud", saves: "saves", about: "about" };

	function select(name) {
		if (!overlay) return;
		currentTab = name;
		overlay.querySelectorAll(".ember-tab").forEach(function (b) {
			var on = b.dataset.tab === name;
			b.classList.toggle("active", on);
			b.setAttribute("aria-selected", on ? "true" : "false");
		});
		if (headTitle) headTitle.textContent = t(TAB_LABELS[name] || name);
		var main = overlay.querySelector(".ember-main");
		main.textContent = "";
		if (name === "status") renderStatus(main);
		else if (name === "config") renderConfig(main);
		else if (name === "games") renderGames(main);
		else if (name === "cloud") renderCloud(main);
		else if (name === "saves") renderSaves(main);
		else renderAbout(main);
	}

	function open() {
		if (overlay) return;
		injectStyles();
		prevFocus = document.getElementById("ember-panel-button") || document.activeElement;
		overlay = el("div");
		overlay.id = "ember-panel-overlay";
		overlay.setAttribute("role", "dialog");
		overlay.setAttribute("aria-modal", "true");
		overlay.setAttribute("aria-label", "ember control panel");
		var win = el("div", "ember-win");
		var head = el("div", "ember-head");
		headTitle = el("h2", "", t("panel"));
		head.appendChild(headTitle);
		var x = el("button", "ember-close", "✕");
		x.type = "button";
		x.setAttribute("aria-label", t("close"));
		x.addEventListener("click", close);
		head.appendChild(x);
		win.appendChild(head);
		var body = el("div", "ember-body");
		var side = el("div", "ember-side");
		side.setAttribute("role", "tablist");
		side.appendChild(tabButton("status", t("status")));
		side.appendChild(tabButton("config", t("config")));
		side.appendChild(tabButton("games", t("games")));
		side.appendChild(tabButton("cloud", t("cloud")));
		side.appendChild(tabButton("saves", t("saves")));
		side.appendChild(tabButton("about", t("about")));
		body.appendChild(side);
		var main = el("div", "ember-main");
		main.setAttribute("role", "tabpanel");
		body.appendChild(main);
		win.appendChild(body);
		liveRegion = el("div", "ember-sr");
		liveRegion.setAttribute("aria-live", "polite");
		liveRegion.setAttribute("role", "status");
		win.appendChild(liveRegion);
		overlay.appendChild(win);
		overlay.addEventListener("click", function (ev) { if (ev.target === overlay) close(); });
		document.addEventListener("keydown", onKey, true);
		document.body.appendChild(overlay);
		select(currentTab || "status");
		var active = side.querySelector(".ember-tab.active") || side.querySelector(".ember-tab");
		if (active) active.focus();
	}

	function resultSpan() {
		return el("span", "ember-result ember-note", "");
	}

	function setResult(node, res, okText) {
		var ok = !!(res && res.ok);
		node.textContent = (res && res.text) ? res.text : ok ? (okText || t("saved")) : t("failed");
		node.className = "ember-result ember-note " + (ok ? "ok" : "fail");
		announce(node.textContent);
		return ok;
	}

	function paintStatus(main, d) {
		main.textContent = "";
		var toolbar = el("div", "ember-field");
		var refresh = el("button", "ember-btn secondary", t("refresh"));
		refresh.type = "button";
		refresh.addEventListener("click", function () { renderStatus(main); });
		toolbar.appendChild(refresh);
		main.appendChild(toolbar);
		var checks = d.checks || [];
		main.appendChild(el("div", "ember-note",
			String(d.fails) + " failure(s), " + String(d.warns) + " warning(s), " + checks.length + " checks"));
		if (!checks.length) {
			main.appendChild(el("div", "ember-note", t("noData")));
			return;
		}
		var order = ["Client", "Library", "Cloud", "Coverage"];
		var groups = {};
		var seen = [];
		checks.forEach(function (c) {
			var g = c.group || "Checks";
			if (!groups[g]) { groups[g] = []; seen.push(g); }
			groups[g].push(c);
		});
		var ordered = order.filter(function (g) { return groups[g]; })
			.concat(seen.filter(function (g) { return order.indexOf(g) < 0; }));
		ordered.forEach(function (g) {
			main.appendChild(el("h3", "", g));
			groups[g].forEach(function (c) {
				var row = el("div", "ember-row");
				row.appendChild(el("span", "", c.label));
				var right = el("span");
				right.appendChild(el("span", c.state === "fail" ? "fail" : c.state === "warn" ? "warn" : "ok", c.value || ""));
				if (c.state && c.state !== "info") {
					right.appendChild(el("span", "ember-pill " + c.state, c.state));
				}
				row.appendChild(right);
				main.appendChild(row);
			});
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
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", (res && res.text) || t("noData"))); }
		});
	}

	var CONFIG_SCHEMA = [
		{ key: "Cloud", kind: "toggle", group: "cfgCloud", restart: true, help: "Serve cloud saves for added games from the local store." },
		{ key: "CloudRemote", kind: "text", group: "cfgCloud", restart: false, help: "rclone remote name used by cloud push/pull. Empty keeps saves local." },
		{ key: "CloudFolder", kind: "text", group: "cfgCloud", restart: false, help: "Folder on the remote that holds ember saves." },
		{ key: "Achievements", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Answer achievement requests for added games." },
		{ key: "AutoUpdateApps", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Let Steam update added apps." },
		{ key: "DisableFamilyShareLock", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Ignore the family-share ownership lock for added apps." },
		{ key: "DisableParentalRestrictions", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Ignore parental restrictions for added apps." },
		{ key: "Notifications", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Show core notifications such as update prompts and warnings." },
		{ key: "ExtendedLogging", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Log pattern resolution and provisioning in detail. Useful for bug reports." },
		{ key: "PatternCache", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Cache downloaded pattern signatures between starts." },
		{ key: "AsyncProvision", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Provision app info in the background instead of blocking on requests." },
		{ key: "InjectAllAdvertisedDlc", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Expose DLC depots advertised in app info for added games." },
		{ key: "NotifyInit", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Show a notification when the core finishes initializing." },
		{ key: "WarnHashMissmatch", kind: "toggle", group: "cfgBehaviour", restart: true, help: "Extra hash-mismatch warnings and synchronous fetch verification." },
		{ key: "LogLevel", kind: "number", group: "cfgDiag", restart: true, help: "0 Once, 1 Debug, 2 Info, 3 Notify short, 4 Notify long, 5 Warn, 6 None." }
	];

	function paintConfig(main, cfg) {
		main.textContent = "";
		var inputs = {};
		var initial = {};
		var fieldResults = {};
		var groupsSeen = [];
		CONFIG_SCHEMA.forEach(function (spec) {
			if (groupsSeen.indexOf(spec.group) < 0) groupsSeen.push(spec.group);
		});
		groupsSeen.forEach(function (group) {
			main.appendChild(el("h3", "", t(group)));
			CONFIG_SCHEMA.filter(function (s) { return s.group === group; }).forEach(function (spec) {
				var key = spec.key;
				var row = el("div", "ember-field");
				var textCol = el("div", "ember-ftext");
				var label = el("label", "", key);
				var id = "ember-cfg-" + key;
				label.setAttribute("for", id);
				textCol.appendChild(label);
				textCol.appendChild(el("div", "ember-help", spec.help));
				if (spec.restart) textCol.appendChild(el("div", "ember-restart", t("restartNeeded")));
				row.appendChild(textCol);
				var input;
				if (spec.kind === "toggle") {
					input = el("input");
					input.type = "checkbox";
					input.checked = /^(yes|true|1)$/i.test(cfg[key] || "no");
				} else {
					input = el("input");
					input.type = spec.kind === "number" ? "number" : "text";
					input.value = cfg[key] || "";
					if (spec.kind === "number") { input.min = "0"; input.max = "6"; input.step = "1"; }
				}
				input.id = id;
				input.dataset.key = key;
				inputs[key] = input;
				initial[key] = spec.kind === "toggle" ? (input.checked ? "yes" : "no") : String(input.value);
				row.appendChild(input);
				var res = resultSpan();
				fieldResults[key] = res;
				row.appendChild(res);
				main.appendChild(row);
			});
		});
		var bar = el("div", "ember-field");
		var save = el("button", "ember-btn", t("save"));
		save.type = "button";
		var result = resultSpan();
		function fieldValue(key) {
			var spec = CONFIG_SCHEMA.filter(function (s) { return s.key === key; })[0];
			return spec.kind === "toggle" ? (inputs[key].checked ? "yes" : "no") : String(inputs[key].value);
		}
		save.addEventListener("click", function () {
			var changed = CONFIG_SCHEMA.map(function (s) { return s.key; }).filter(function (key) {
				return fieldValue(key) !== initial[key];
			});
			if (!changed.length) {
				result.textContent = t("noChanges");
				result.className = "ember-result ember-note ok";
				announce(result.textContent);
				return;
			}
			save.disabled = true;
			result.textContent = t("saving");
			result.className = "ember-result ember-note";
			var failures = [];
			var chain = Promise.resolve();
			changed.forEach(function (key) {
				chain = chain.then(function () {
					var value = fieldValue(key);
					return send("config.set", { key: key, value: value }).then(function (r) {
						var ok = setResult(fieldResults[key], r, t("saved"));
						if (ok) {
							initial[key] = value;
							if (window.__emberData && window.__emberData.config) window.__emberData.config[key] = value;
						} else {
							failures.push(key);
						}
					});
				});
			});
			chain.then(function () {
				save.disabled = false;
				if (failures.length) {
					result.textContent = t("failed") + ": " + failures.join(", ");
					result.className = "ember-result ember-note fail";
				} else {
					result.textContent = t("saved");
					result.className = "ember-result ember-note ok";
				}
				announce(result.textContent);
			});
		});
		bar.appendChild(save);
		bar.appendChild(result);
		main.appendChild(bar);
	}

	function renderConfig(main) {
		if (window.__emberData && window.__emberData.config) {
			paintConfig(main, window.__emberData.config);
			return;
		}
		main.appendChild(el("div", "ember-note", t("loading")));
		send("config.get").then(function (res) {
			if (res && res.config) paintConfig(main, res.config);
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", (res && res.text) || t("noData"))); }
		});
	}

	function renderGames(main) {
		main.textContent = "";
		var currentGames = null;
		var bar = el("div", "ember-field");
		var textCol = el("div", "ember-ftext");
		var label = el("label", "", t("gamesImport"));
		label.setAttribute("for", "ember-import-file");
		textCol.appendChild(label);
		bar.appendChild(textCol);
		var input = el("input");
		input.type = "file";
		input.id = "ember-import-file";
		// No accept attribute: Steam's CEF dialog turns each accept token
		// into its own filter and defaults to the first (*.lua), hiding
		// .zip files until switched by hand. Unfiltered, both show at
		// once; the change handler and the host reject anything else.
		input.setAttribute("aria-label", t("gamesImport"));
		bar.appendChild(input);
		main.appendChild(bar);

		var status = resultSpan();
		status.style.display = "block";
		main.appendChild(status);

		var progressWrap = el("div");
		progressWrap.style.display = "none";
		var progress = el("div", "ember-progress");
		progress.setAttribute("role", "progressbar");
		progress.setAttribute("aria-label", t("importProgress"));
		progress.setAttribute("aria-valuemin", "0");
		progress.setAttribute("aria-valuemax", "100");
		progress.setAttribute("aria-valuenow", "0");
		var progressBar = el("div", "ember-bar");
		progress.appendChild(progressBar);
		progressWrap.appendChild(progress);
		var progressText = el("div", "ember-note", "");
		progressWrap.appendChild(progressText);
		var importButtons = el("div", "ember-field");
		var resumeBtn = el("button", "ember-btn secondary", t("resume"));
		resumeBtn.type = "button";
		resumeBtn.style.display = "none";
		var cancelBtn = el("button", "ember-btn secondary", t("cancel"));
		cancelBtn.type = "button";
		cancelBtn.style.display = "none";
		importButtons.appendChild(resumeBtn);
		importButtons.appendChild(cancelBtn);
		progressWrap.appendChild(importButtons);
		main.appendChild(progressWrap);

		var list = el("div");
		main.appendChild(list);

		function setStatus(text, ok) {
			status.textContent = text;
			status.className = "ember-result ember-note " + (ok ? "ok" : "fail");
			announce(text);
		}

		function setProgress(received, total) {
			var pct = total ? Math.round((received / total) * 100) : 0;
			progressBar.style.width = pct + "%";
			progress.setAttribute("aria-valuenow", String(pct));
			progressText.textContent = t("importing") + " " + received + " / " + total + " bytes (" + pct + "%)";
		}

		function showImportControls(showCancel, showResume) {
			progressWrap.style.display = "";
			cancelBtn.style.display = showCancel ? "" : "none";
			resumeBtn.style.display = showResume ? "" : "none";
		}

		function paint(games) {
			currentGames = games;
			list.textContent = "";
			if (!games.length) {
				list.appendChild(el("div", "ember-note", t("gamesEmpty")));
				return;
			}
			games.forEach(function (g) {
				if (confirmingRemove === String(g.appid)) {
					var box = el("div", "ember-confirm");
					box.appendChild(el("span", "", t("removeQuestion") + " " + g.script));
					var yes = el("button", "ember-btn danger", t("gamesRemove"));
					yes.type = "button";
					var no = el("button", "ember-btn secondary", t("cancel"));
					no.type = "button";
					no.addEventListener("click", function () {
						confirmingRemove = null;
						paint(currentGames);
					});
					yes.addEventListener("click", function () {
						yes.disabled = true;
						no.disabled = true;
						send("games.remove", { appid: String(g.appid) }).then(function (r) {
							confirmingRemove = null;
							if (r && r.ok) {
								setStatus(r.text || t("gamesRemove"), true);
								if (window.__emberData) window.__emberData.games = null;
								load(true);
							} else {
								setStatus((r && r.text) || t("failed"), false);
								paint(currentGames);
							}
						});
					});
					box.appendChild(yes);
					box.appendChild(no);
					list.appendChild(box);
					return;
				}
				var row = el("div", "ember-row ember-game");
				var left = el("span");
				left.appendChild(el("span", "ember-id", String(g.appid)));
				left.appendChild(el("span", "", g.script));
				left.appendChild(el("span", "ember-counts", " · " + g.apps + " app(s), " + g.pins + " pin(s)"));
				row.appendChild(left);
				var right = el("span");
				var link = el("a", "", t("store"));
				link.href = "https://store.steampowered.com/app/" + encodeURIComponent(String(g.appid));
				link.target = "_blank";
				link.rel = "noopener noreferrer";
				right.appendChild(link);
				var b = el("button", "ember-btn secondary", t("gamesRemove"));
				b.type = "button";
				b.setAttribute("aria-label", t("gamesRemove") + " " + g.script);
				b.addEventListener("click", function () {
					confirmingRemove = String(g.appid);
					paint(currentGames);
					var yesBtn = list.querySelector(".ember-confirm .danger");
					if (yesBtn) yesBtn.focus();
				});
				right.appendChild(b);
				row.appendChild(right);
				list.appendChild(row);
			});
		}

		function load(force) {
			var cached = !force && window.__emberData && window.__emberData.games;
			if (cached) { paint(cached); return; }
			list.textContent = "";
			list.appendChild(el("div", "ember-note", t("loading")));
			send("games.list").then(function (res) {
				if (res && res.games) {
					if (window.__emberData) window.__emberData.games = res.games;
					paint(res.games);
				} else {
					list.textContent = "";
					list.appendChild(el("div", "ember-note", (res && res.text) || t("noData")));
				}
			});
		}

		function fileToB64(file, offset, length) {
			var blob = file.slice(offset, offset + length);
			var read;
			if (blob.arrayBuffer) {
				read = blob.arrayBuffer();
			} else {
				read = new Promise(function (resolve, reject) {
					var fr = new FileReader();
					fr.onload = function () { resolve(fr.result); };
					fr.onerror = function () { reject(new Error("read failed")); };
					fr.readAsArrayBuffer(blob);
				});
			}
			return read.then(function (buf) {
				var bytes = new Uint8Array(buf);
				var bin = "";
				for (var i = 0; i < bytes.length; i += 32768) {
					bin += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(i + 32768, bytes.length)));
				}
				return btoa(bin);
			});
		}

		function failImport(st, message) {
			if (importState !== st) return;
			setStatus(t("failed") + ": " + message, false);
			showImportControls(true, true);
		}

		function commitImport(st) {
			setStatus(t("importing") + " " + st.name + "…", true);
			send("games.import.commit", { upload: st.upload, name: st.name, size: String(st.size) }).then(function (r) {
				if (importState !== st) return;
				if (r && r.ok) {
					importState = null;
					progressWrap.style.display = "none";
					input.value = "";
					setStatus(r.text || t("saved"), true);
					if (window.__emberData) window.__emberData.games = null;
					load(true);
				} else {
					failImport(st, (r && r.text) || t("failed"));
				}
			});
		}

		function pumpBatch(st) {
			if (importState !== st) return;
			if (st.offset >= st.size) { commitImport(st); return; }
			var plan = [];
			var off = st.offset;
			while (plan.length < 16 && off < st.size) {
				var len = Math.min(st.chunk, st.size - off);
				plan.push({ offset: off, length: len });
				off += len;
			}
			var sends = [];
			var chain = Promise.resolve();
			plan.forEach(function (step) {
				chain = chain.then(function () {
					return fileToB64(st.file, step.offset, step.length).then(function (data) {
						sends.push(send("games.import.chunk", {
							upload: st.upload, offset: String(step.offset), data: data
						}));
					});
				});
			});
			chain.then(function () { return Promise.all(sends); }).then(function (results) {
				if (importState !== st) return;
				var received = st.offset;
				for (var i = 0; i < results.length; i++) {
					var r = results[i];
					if (!r || !r.ok || typeof r.received !== "number" || r.received !== plan[i].offset + plan[i].length) {
						failImport(st, (r && r.text) || ("chunk at " + plan[i].offset));
						setProgress(received, st.size);
						return;
					}
					received = r.received;
				}
				st.offset = received;
				setProgress(received, st.size);
				pumpBatch(st);
			}).catch(function (err) {
				failImport(st, (err && err.message) || "read failed");
			});
		}

		resumeBtn.addEventListener("click", function () {
			if (!importState) return;
			resumeBtn.style.display = "none";
			setStatus(t("importing") + " " + importState.name + "…", true);
			pumpBatch(importState);
		});

		cancelBtn.addEventListener("click", function () {
			var st = importState;
			importState = null;
			progressWrap.style.display = "none";
			input.value = "";
			if (st && st.upload) {
				send("games.import.abort", { upload: st.upload });
			}
			setStatus(t("cancel"), false);
		});

		input.addEventListener("change", function () {
			var f = input.files && input.files[0];
			if (!f) return;
			if (!/\.(lua|zip)$/i.test(f.name)) {
				setStatus("only .lua or .zip", false);
				input.value = "";
				return;
			}
			if (f.size > 64 * 1024 * 1024) {
				setStatus(t("failed") + ": file too large (64 MB)", false);
				input.value = "";
				return;
			}
			setStatus(t("importing") + " " + f.name + "…", true);
			send("games.import.begin", { name: f.name, size: String(f.size) }).then(function (r) {
				if (!r || !r.ok || !r.upload) {
					setStatus(t("failed") + ": " + ((r && r.text) || t("noData")), false);
					input.value = "";
					return;
				}
				importState = {
					file: f, name: f.name, size: f.size,
					upload: r.upload, chunk: r.chunk || 65536, offset: 0
				};
				showImportControls(true, false);
				setProgress(0, f.size);
				pumpBatch(importState);
			});
		});

		load(false);
	}

	function renderCloud(main) {
		main.textContent = "";
		cloudView = "status";
		var bar = el("div", "ember-field");
		var buttons = [];
		function button(label, fn, view) {
			var b = el("button", "ember-btn secondary", label);
			b.type = "button";
			b.addEventListener("click", function () { loadPane(fn, view); });
			buttons.push(b);
			return b;
		}
		bar.appendChild(button(t("refresh"), "cloud.status", "status"));
		bar.appendChild(button(t("conflicts"), "cloud.conflicts", "conflicts"));
		bar.appendChild(button(t("gc"), "cloud.gc", "gc"));
		main.appendChild(bar);
		var pane = el("pre", "ember-pre", t("loading"));
		main.appendChild(pane);
		var gcBar = el("div");
		gcBar.style.display = "none";
		var gcBtn = el("button", "ember-btn danger", t("removeListed"));
		gcBtn.type = "button";
		function gcIdle() {
			gcBar.textContent = "";
			gcBar.appendChild(el("div", "ember-note", t("dryRun")));
			gcBtn.disabled = false;
			gcBar.appendChild(gcBtn);
		}
		gcIdle();
		main.appendChild(gcBar);

		function setButtons(disabled) {
			buttons.forEach(function (b) { b.disabled = disabled; });
		}

		function loadPane(fn, view) {
			cloudView = view;
			if (view === "gc") gcIdle();
			gcBar.style.display = view === "gc" ? "" : "none";
			pane.textContent = t("loading");
			pane.className = "ember-pre";
			setButtons(true);
			send(fn).then(function (r) {
				setButtons(false);
				if (!overlay || currentTab !== "cloud") return;
				if (r && r.text) {
					pane.textContent = r.text;
				} else {
					pane.textContent = (r && r.error) || t("noData");
				}
				pane.className = "ember-pre" + (r && r.ok === false ? " fail" : "");
				if (r && r.ok === false) announce(r.text || t("failed"));
			});
		}

		gcBtn.addEventListener("click", function () {
			gcBar.textContent = "";
			gcBar.appendChild(el("span", "ember-note", t("removeListed") + "? "));
			var yes = el("button", "ember-btn danger", t("gamesRemove"));
			yes.type = "button";
			var no = el("button", "ember-btn secondary", t("cancel"));
			no.type = "button";
			no.addEventListener("click", gcIdle);
			yes.addEventListener("click", function () {
				yes.disabled = true;
				no.disabled = true;
				setButtons(true);
				send("cloud.gcApply").then(function (r) {
					setButtons(false);
					pane.textContent = (r && r.text) || t("noData");
					announce(pane.textContent);
					gcIdle();
				});
			});
			gcBar.appendChild(yes);
			gcBar.appendChild(no);
			yes.focus();
		});

		if (window.__emberData && window.__emberData.cloud) {
			pane.textContent = window.__emberData.cloud;
		} else {
			loadPane("cloud.status", "status");
		}
	}

	function paintAbout(main, res) {
		main.textContent = "";
		var latestStable = res.latestStable || (res.channel === "stable" ? res.latest : "");
		var latestBeta = res.latestBeta || (res.channel === "beta" ? res.latest : "");
		[
			["channel", res.channel],
			["installed", res.installed],
			["latestStable", latestStable],
			["latestBeta", latestBeta]
		].forEach(function (pair) {
			var row = el("div", "ember-row");
			row.appendChild(el("span", "", t(pair[0])));
			var stale = pair[1] && res.installed && pair[1] !== res.installed;
			row.appendChild(el("span", stale ? "warn" : "ok", pair[1] || (pair[0] === "installed" ? "unknown" : "")));
			main.appendChild(row);
		});
		main.appendChild(el("div", "ember-note", t("channelNote")));
		var bar = el("div", "ember-field");
		var result = resultSpan();
		var logs = el("button", "ember-btn secondary", t("logs"));
		logs.type = "button";
		logs.addEventListener("click", function () {
			logs.disabled = true;
			result.textContent = t("loading");
			result.className = "ember-result ember-note";
			send("logs.save").then(function (r) {
				logs.disabled = false;
				setResult(result, r, t("saved"));
			});
		});
		bar.appendChild(logs);
		bar.appendChild(result);
		main.appendChild(bar);

		var themeRow = el("div", "ember-field");
		var themeText = el("div", "ember-ftext");
		var themeLabel = el("label", "", t("theme"));
		themeLabel.setAttribute("for", "ember-theme-select");
		themeText.appendChild(themeLabel);
		themeRow.appendChild(themeText);
		var sel = el("select");
		sel.id = "ember-theme-select";
		var none = el("option", "", "default");
		none.value = "";
		sel.appendChild(none);
		themeRow.appendChild(sel);
		var themeResult = resultSpan();
		themeRow.appendChild(themeResult);
		main.appendChild(themeRow);
		var style = document.getElementById("ember-theme");
		if (!style) {
			style = el("style");
			style.id = "ember-theme";
			document.head.appendChild(style);
		}
		sel.addEventListener("change", function () {
			if (!sel.value) { style.textContent = ""; return; }
			send("theme.get", { name: sel.value }).then(function (r) {
				if (r && r.ok && r.css) {
					style.textContent = r.css;
					themeResult.textContent = "";
					announce(t("theme") + ": " + sel.value);
				} else {
					setResult(themeResult, r, "");
				}
			});
		});
		send("themes").then(function (r) {
			if (!r || !r.themes) return;
			r.themes.forEach(function (name) {
				var o = el("option", "", name);
				o.value = name;
				sel.appendChild(o);
			});
		});
	}

	function renderSaves(main) {
		main.textContent = "";
		var savesBusy = false;
		var buttons = [];
		function setBusy(v) {
			savesBusy = v;
			for (var i = 0; i < buttons.length; i++) buttons[i].disabled = v;
		}
		function makeButton(label, parent, onClick, cls) {
			var b = el("button", cls || "ember-btn secondary", label);
			b.type = "button";
			b.addEventListener("click", function () {
				if (savesBusy) return;
				setBusy(true);
				onClick();
			});
			buttons.push(b);
			parent.appendChild(b);
			return b;
		}
		function stale() { return !overlay || currentTab !== "saves"; }

		var bar = el("div", "ember-field");
		var review = el("div");
		review.style.display = "none";
		var list = el("div");
		var out = el("pre", "ember-pre", "");
		out.style.display = "none";
		var lastGames = [];
		var pendingRestore = null;
		function showText(text, failed) {
			out.style.display = "";
			out.textContent = text || "";
			out.className = "ember-pre" + (failed ? " fail" : "");
			announce(text || "");
		}
		function refreshRows() { renderGames(lastGames); }

		function fireBackup(name) {
			showText(t("loading"));
			send("saves.backup", { title: name }).then(function (rb) {
				if (stale()) { setBusy(false); return; }
				showText((rb && rb.text) || t("failed"), !(rb && rb.ok));
				// Stay busy through the rescan so no second operation can
				// start while one is still landing.
				send("saves.scan").then(function (r2) {
					setBusy(false);
					if (stale()) return;
					if (r2 && r2.ok !== false) renderGames(r2.games || []);
				});
			});
		}

		function fireRestore(name) {
			pendingRestore = null;
			showText(t("loading"));
			send("saves.restore", { title: name }).then(function (r) {
				setBusy(false);
				if (stale()) return;
				showText((r && r.text) || t("failed"), !(r && r.ok));
			});
		}

		function renderGames(games) {
			lastGames = games || [];
			list.textContent = "";
			if (!lastGames.length) {
				list.appendChild(el("div", "ember-note", t("noSaves")));
				return;
			}
			lastGames.forEach(function (g) {
				var row = el("div");
				row.style.cssText = "display:flex;align-items:center;gap:10px;padding:3px 0;border-bottom:1px solid #2a2d34";
				var name = el("span", "", g.name || "?");
				name.style.fontWeight = "600";
				name.style.flex = "1";
				var size = el("span", "ember-note", g.size || "");
				row.appendChild(name);
				row.appendChild(size);
				if (pendingRestore === g.name) {
					row.appendChild(el("span", "ember-note", t("restoreQuestion") + " " + t("snapshotNote")));
					makeButton(t("restore"), row, function () { fireRestore(g.name); }, "ember-btn danger");
					makeButton(t("cancel"), row, function () {
						pendingRestore = null;
						setBusy(false);
						refreshRows();
					});
				} else {
					makeButton(t("backup"), row, function () { fireBackup(g.name); });
					makeButton(t("restore"), row, function () {
						pendingRestore = g.name;
						// The click wrapper raised busy; a pure view change must
						// lower it again or Confirm/Cancel would be dead buttons.
						setBusy(false);
						refreshRows();
					}, "ember-btn danger");
				}
				list.appendChild(row);
			});
		}

		function doScan() {
			list.textContent = "";
			list.appendChild(el("div", "ember-note", t("scanning")));
			out.style.display = "none";
			send("saves.scan").then(function (r) {
				setBusy(false);
				if (stale()) return;
				if (!r || r.ok === false) {
					list.textContent = "";
					showText((r && r.text) || t("noData"), true);
					return;
				}
				renderGames(r.games || []);
			});
		}

		function runCloudOp(fnName) {
			showText(t("loading"));
			send(fnName).then(function (r) {
				setBusy(false);
				if (stale()) return;
				showText((r && r.text) || (r && r.error) || t("noData"), !!(r && r.ok === false));
			});
		}

		function clearReview() {
			review.textContent = "";
			review.style.display = "none";
		}
		// Complete lists inside the scrollable pre: the review shows the
		// whole destructive plan, never a capped subset described as complete.
		function pathLines(paths) {
			var lines = [];
			for (var i = 0; i < paths.length; i++) lines.push("  " + paths[i]);
			return lines.join("\n");
		}
		function renderPlan(p, execFn, previewFn) {
			clearReview();
			out.style.display = "none";
			review.style.display = "";
			var lines = [];
			lines.push(t("reviewTitle") + " — " + (p.direction === "push" ? t("dirPush") : t("dirPull")));
			lines.push((p.direction === "push" ? t("pushCopies") : t("pullCopies")) + ": " + p.copies);
			lines.push(t("delCount") + ": " + p.deletes);
			if (p.copies > 0) {
				lines.push("");
				lines.push(pathLines(p.copyPaths || []));
			}
			if (p.deletes > 0) {
				lines.push("");
				lines.push(p.direction === "push" ? t("delRemoteWarn") : t("delLocalWarn"));
				lines.push(pathLines(p.deletePaths || []));
			}
			var body = el("pre", "ember-pre", "");
			body.textContent = lines.join("\n");
			review.appendChild(body);
			var actions = el("div", "ember-field");
			var cancelBtn = el("button", "ember-btn secondary", t("cancel"));
			cancelBtn.type = "button";
			cancelBtn.addEventListener("click", function () {
				clearReview();
				showText(t("opCancelled"));
			});
			var go = makeButton(p.destructive ? t("confirmSync") : t("continueBtn"), actions, function () {
				cancelBtn.disabled = true;
				clearReview();
				showText(t("loading"));
				send(execFn, { approve: p.planId }).then(function (r) {
					setBusy(false);
					if (stale()) return;
					if (r && r.ok) {
						showText((r.text && r.text !== "") ? r.text : t("saved"), false);
						send("saves.scan").then(function (r2) {
							if (stale()) return;
							if (r2 && r2.ok !== false) renderGames(r2.games || []);
						});
					} else if (r && r.planChanged) {
						announce(t("planChanged"));
						startPreview(previewFn, execFn);
					} else {
						showText((r && r.text) || t("failed"), true);
					}
				});
			}, p.destructive ? "ember-btn danger" : "ember-btn secondary");
			actions.appendChild(cancelBtn);
			review.appendChild(actions);
		}
		function startPreview(previewFn, execFn) {
			showText(t("loading"));
			send(previewFn).then(function (r) {
				setBusy(false);
				if (stale()) return;
				if (!r || r.ok === false) {
					clearReview();
					showText((r && r.text) || t("failed"), true);
					return;
				}
				renderPlan(r, execFn, previewFn);
			});
		}

		makeButton(t("refresh"), bar, function () { doScan(); });
		makeButton(t("push"), bar, function () { startPreview("cloud.pushPreview", "cloud.pushExecute"); });
		makeButton(t("pull"), bar, function () { startPreview("cloud.pullPreview", "cloud.pullExecute"); });
		makeButton(t("preview"), bar, function () { runCloudOp("cloud.pushDryRun"); });
		makeButton(t("history"), bar, function () { runCloudOp("cloud.history"); });
		makeButton(t("status"), bar, function () { runCloudOp("cloud.status"); });
		main.appendChild(bar);
		main.appendChild(review);
		main.appendChild(list);
		main.appendChild(out);
		setBusy(true);
		doScan();
	}

	function renderAbout(main) {
		var cached = window.__emberData;
		if (cached && cached.channel) {
			paintAbout(main, cached);
			return;
		}
		main.appendChild(el("div", "ember-note", t("loading")));
		send("update.check").then(function (res) {
			if (res && res.channel) paintAbout(main, res);
			else { main.textContent = ""; main.appendChild(el("div", "ember-note", (res && res.text) || t("noData"))); }
		});
	}

	function captureButton(ev) {
		var button = document.getElementById("ember-panel-button");
		if (!button) return;
		var r = button.getBoundingClientRect();
		if (ev.clientX < r.left - 2 || ev.clientX > r.right + 2 ||
			ev.clientY < r.top - 2 || ev.clientY > r.bottom + 2) return;
		ev.preventDefault();
		ev.stopPropagation();
		open();
	}
	document.addEventListener("pointerdown", captureButton, true);
	document.addEventListener("click", captureButton, true);

	var ensureTimer = setInterval(ensureButton, 1500);
	window.__emberPanelCleanup = function () {
		clearInterval(pollTimer);
		clearInterval(ensureTimer);
		document.removeEventListener("keydown", onKey, true);
		document.removeEventListener("pointerdown", captureButton, true);
		document.removeEventListener("click", captureButton, true);
	};
	ensureButton();

	return "ok: panel";
})();
