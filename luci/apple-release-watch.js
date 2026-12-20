'use strict';
'require view';
'require fs';
'require ui';
'require poll';

// LuCI page for the Apple release watcher: status and history written by the watcher, the systems to
// watch (settings.json), the Bark links (config.json) and buttons that start run.sh.
const ROOT = '/root/apple-release-watch';
const STATUS = '/tmp/apple-release-watch/status.json';
const RUN = ROOT + '/run.sh';
const SYSTEMS = [ 'iOS', 'iPadOS', 'macOS', 'watchOS', 'tvOS', 'visionOS', 'audioOS' ];
const SYSTEM_LABEL = { iOS: 'iOS（iPhone）', iPadOS: 'iPadOS（iPad）', macOS: 'macOS（Mac）', watchOS: 'watchOS（Apple Watch）',
	tvOS: 'tvOS（Apple TV）', visionOS: 'visionOS（Vision Pro）', audioOS: 'audioOS（HomePod）' };
const SYSTEM_SHORT = { iOS: 'iOS', iPadOS: 'iPadOS', macOS: 'macOS', watchOS: 'watchOS', tvOS: 'tvOS', visionOS: 'visionOS', audioOS: 'audioOS' };
const NAMES = SYSTEMS.join('|');

function sourceLabel(id) {
	if (id === 'apple-releases') return 'Apple 开发者发布页（RSS）';
	let m = new RegExp('^(' + NAMES + ')-alternate-release$').exec(id);
	if (m) return m[1] + ' 上一代正式版';
	m = new RegExp('^(' + NAMES + ')-release$').exec(id);
	if (m) return m[1] + ' 正式版';
	m = new RegExp('^(' + NAMES + ')-(developer|public)-(\\d+)$').exec(id);
	if (m) return m[1] + ' ' + m[3] + (m[2] === 'developer' ? ' 开发者测试版' : ' 公测版');
	return id;
}

// feed first, then system by system: release channels, then the beta channels from the newest major down
function sourceRank(id) {
	if (id === 'apple-releases') return [ 0, 0, 0, 0 ];
	let m = new RegExp('^(' + NAMES + ')-(alternate-)?release$').exec(id);
	if (m) return [ 1 + SYSTEMS.indexOf(m[1]), 0, m[2] ? 1 : 0, 0 ];
	m = new RegExp('^(' + NAMES + ')-(developer|public)-(\\d+)$').exec(id);
	if (m) return [ 1 + SYSTEMS.indexOf(m[1]), 1, -Number(m[3]), m[2] === 'developer' ? 0 : 1 ];
	return [ 9, 0, 0, 0 ];
}

function parseJSON(text) {
	try { const v = JSON.parse(text || ''); return (v && typeof v === 'object') ? v : null; } catch (e) { return null; }
}

// A pasted link may carry example text after the key; a bare key means the official server.
function normalizeLink(value) {
	const v = String(value || '').trim();
	const m = /^(https?:\/\/)([^\/?#\s]+)\/([A-Za-z0-9_-]{9,64})(?:[\/?#].*)?$/.exec(v);
	if (m) {
		const host = /^(?:[a-z0-9_][a-z0-9._-]*|\[[a-f0-9:.]+\])(?::(\d+))?$/i.exec(m[2]);
		if (!host || (host[1] && (+host[1] < 1 || +host[1] > 65535))) return null;
		return m[1] + m[2].toLowerCase() + '/' + m[3];
	}
	if (/^[A-Za-z0-9_-]{9,64}$/.test(v)) return 'https://api.day.app/' + v;
	return null;
}

// One entry per key: the normalized link, its note name and the systems it wants
// (no entry for a system means it is received). The older bark_urls list and the
// single bark_key still open as entries that receive everything.
function barkEntries(text) {
	const config = parseJSON(text) || {};
	const out = [];
	const seen = {};
	const add = function(url, name, systems) {
		const link = normalizeLink(url);
		if (!link || seen[link]) return;
		seen[link] = true;
		const sys = {};
		if (systems && typeof systems === 'object')
			SYSTEMS.forEach(function(n) { if (systems[n] === false) sys[n] = false; });
		out.push({ url: link, name: typeof name === 'string' ? name : '', systems: sys });
	};
	(Array.isArray(config.bark_keys) ? config.bark_keys : []).forEach(function(e) {
		if (e && typeof e === 'object') add(e.url, e.name, e.systems);
	});
	if (!out.length)
		(Array.isArray(config.bark_urls) ? config.bark_urls : []).forEach(function(v) { add(v); });
	if (!out.length && config.bark_key) add(config.bark_key);
	return out;
}

function enabledSystems(text) {
	const chosen = (parseJSON(text) || {}).systems || {};
	const out = {};
	SYSTEMS.forEach(function(name) { out[name] = chosen[name] !== false; });
	return out;
}

const EVENTS = {
	'NOTIFY': [ '新版本', 'new' ], 'ALSO': [ '其他源确认', 'info' ], 'PUSH-FAIL': [ '推送失败', 'bad' ],
	'PUSH-RETRY': [ '补发成功', 'ok' ],
	'PUSH-PARTIAL': [ '部分地址失败', 'warn' ], 'SOURCE-DOWN': [ '源失败', 'bad' ], 'SOURCE-UP': [ '源恢复', 'ok' ],
	'ALERT': [ '告警', 'bad' ], 'MIGRATED': [ '升级', 'info' ], 'SYSTEM-ON': [ '开启系统', 'info' ], 'SYSTEM-OFF': [ '关闭系统', 'info' ],
	'STALE': [ '旧条目未推送', 'info' ], 'FLOOD': [ '发布源变动', 'warn' ]
};

function parseHistory(text) {
	const rows = [];
	(text || '').split('\n').forEach(function(line) {
		const m = /^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (\S+) ?(.*)$/.exec(line);
		if (m) rows.push({ time: m[1], type: m[2], text: m[3] });
	});
	return rows.reverse();
}

function tag(text, tone) {
	const colors = { ok: '#16a34a', bad: '#dc2626', info: '#64748b', new: '#4f46e5', warn: '#d97706' };
	return E('span', { 'style': 'display:inline-block;padding:1px 8px;border-radius:999px;font-size:12px;color:#fff;white-space:nowrap;background:' + (colors[tone] || colors.info) }, text);
}

return view.extend({
	filter: 'all',
	links: [],

	load: function() {
		return Promise.all([
			L.resolveDefault(fs.read(STATUS), ''),
			L.resolveDefault(fs.read(ROOT + '/history.log'), ''),
			L.resolveDefault(fs.read(ROOT + '/config.json'), ''),
			L.resolveDefault(fs.stat(ROOT + '/disabled'), null),
			L.resolveDefault(fs.stat(RUN), null),
			L.resolveDefault(fs.read(ROOT + '/settings.json'), '')
		]);
	},

	summary: function(status, links, paused, installed, systems) {
		const sources = status ? Object.keys(status.sources || {}) : [];
		const failed = sources.filter(function(id) { return !status.sources[id].ok; });
		const watched = SYSTEMS.filter(function(name) { return systems[name]; });
		const cells = [
			[ '监控状态', !installed ? tag('未安装', 'bad') : paused ? tag('已暂停', 'warn') : watched.length ? tag('运行中', 'ok') : tag('没有开启任何系统', 'warn'),
			  watched.length ? '监控 ' + watched.join('、') + '。北京时间 00–08 点每分钟检查，其余时间每 5 分钟' : '在下面打开至少一个系统' ],
			[ '最近一次检查', status ? status.finished_at || status.checked_at : '还没有记录',
			  status ? '耗时 ' + (status.duration != null ? status.duration : '?') + ' 秒' + (status.retried ? '，重试 ' + status.retried.length + ' 个源' : '') : '安装后的第一次检查会建立基线，不推送' ],
			[ '抓取源', status ? (sources.length - failed.length) + ' / ' + sources.length + ' 正常' : '—',
			  failed.length ? '失败：' + failed.map(sourceLabel).join('、') : status ? '全部可用' : '' ],
			[ 'Bark 推送', links.length ? tag('已配置 ' + links.length + ' 个密钥', 'ok') : tag('未配置', 'bad'),
			  status && status.pending ? tag(status.pending + ' 条版本通知待补发', 'warn') : links.length ? '在下面查看和修改' : '填写 Bark 推送密钥后才会推送' ]
		];
		return E('div', { 'id': 'arw-summary', 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px;margin-bottom:16px' },
			cells.map(function(c) {
				return E('div', { 'class': 'cbi-section', 'style': 'margin:0;padding:12px 14px' }, [
					E('div', { 'style': 'font-size:12px;opacity:.7' }, c[0]),
					E('div', { 'style': 'font-size:16px;font-weight:600;margin:4px 0' }, [ c[1] ]),
					E('div', { 'style': 'font-size:12px;opacity:.7' }, c[2])
				]);
			}));
	},

	systemsSection: function(systems) {
		const self = this;
		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, '监控的系统'),
			E('div', { 'class': 'cbi-section-descr' }, '关掉的系统不再查询，也不推送。打开一个系统时，先把 Apple 当前提供的版本记为基线，之后出现的新版本才会推送。'),
			E('div', { 'id': 'arw-systems', 'style': 'display:flex;flex-wrap:wrap;gap:8px 24px;padding:4px 1rem 12px' }, SYSTEMS.map(function(name) {
				const box = E('input', { 'type': 'checkbox', 'data-system': name, 'change': function() { return self.saveSystems(); } });
				box.checked = !!systems[name];
				return E('label', { 'style': 'display:flex;align-items:center;gap:6px;cursor:pointer' }, [ box, E('span', {}, SYSTEM_LABEL[name]) ]);
			}))
		]);
	},

// One key per row: the link, a note name, and per-system checkboxes. A checkbox that is
// off means this device does not receive that system's pushes; the system itself keeps
// being watched for the other keys.
	barkRow: function(entry) {
		const e2 = entry || { url: '', name: '', systems: {} };
		const input = E('input', { 'type': 'text', 'class': 'cbi-input-text arw-key-url', 'style': 'flex:1;min-width:0', 'value': e2.url || '',
			'placeholder': 'https://api.day.app/你的Key', 'autocomplete': 'off', 'spellcheck': 'false' });
		const name = E('input', { 'type': 'text', 'class': 'cbi-input-text arw-key-name', 'style': 'width:130px;flex:none', 'value': e2.name || '',
			'placeholder': '备注名（可选）', 'maxlength': '40', 'autocomplete': 'off', 'spellcheck': 'false' });
		const sysBoxes = E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:4px 14px;padding:6px 0 0' }, SYSTEMS.map(function(n) {
			const box = E('input', { 'type': 'checkbox', 'class': 'arw-key-sys', 'data-system': n });
			box.checked = !e2.systems || e2.systems[n] !== false;
			return E('label', { 'style': 'display:flex;align-items:center;gap:4px;cursor:pointer;font-size:12px;opacity:.85' }, [ box, E('span', {}, SYSTEM_SHORT[n]) ]);
		}));
		const row = E('div', { 'class': 'arw-bark-row', 'style': 'margin-bottom:10px;padding:8px 10px;border:1px solid rgba(128,128,128,.25);border-radius:4px' }, [
			E('div', { 'style': 'display:flex;gap:8px' }, [
				input, name,
				E('button', { 'class': 'btn cbi-button cbi-button-remove', 'style': 'flex:none', 'click': function() { row.parentNode.removeChild(row); } }, '删除')
			]),
			sysBoxes
		]);
		return row;
	},

	barkSection: function(entries) {
		const self = this;
		const list = E('div', { 'id': 'arw-bark-list', 'style': 'padding:0 1rem' },
			(entries.length ? entries : [ null ]).map(function(e) { return self.barkRow(e); }));
		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, 'Bark 推送密钥'),
			E('div', { 'class': 'cbi-section-descr' }, '每行一个密钥，可以给它起备注名，并单独勾选它接收哪些系统的推送。填 Bark App 里的推送链接，形如 https://api.day.app/你的Key；自建 Bark 服务器的链接也可以。'),
			list,
			E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:8px;padding:0 1rem 12px' }, [
				E('button', { 'class': 'btn cbi-button', 'id': 'arw-bark-add', 'click': function() { list.appendChild(self.barkRow(null)); } }, '添加密钥'),
				E('button', { 'class': 'btn cbi-button cbi-button-positive', 'id': 'arw-bark-save', 'click': function(ev) { return self.saveBark(ev.currentTarget); } }, '保存'),
				E('button', { 'class': 'btn cbi-button', 'id': 'arw-test', 'click': function(ev) { return self.testPush(ev.currentTarget); } }, '发送测试推送')
			])
		]);
	},

	sourceTable: function(status) {
		const table = E('table', { 'class': 'table', 'id': 'arw-sources' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, '抓取源'), E('th', { 'class': 'th' }, '状态'), E('th', { 'class': 'th' }, '当前提供的版本')
			])
		]);
		const ids = status ? Object.keys(status.sources || {}) : [];
		ids.sort(function(a, b) {
			const x = sourceRank(a), y = sourceRank(b);
			return x[0] - y[0] || x[1] - y[1] || x[2] - y[2] || x[3] - y[3] || a.localeCompare(b);
		});
		ids.forEach(function(id) {
			const s = status.sources[id];
			const versions = s.ok ? (s.available && s.available.length ? s.available.slice(0, 6).join('，') + (s.available.length > 6 ? ' 等 ' + s.available.length + ' 个' : '') : /-(developer|public)-/.test(id) ? '没有比正式版更新的测试版' : '当前没有提供版本') : (s.error || '失败');
			table.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'data-title': '抓取源' }, [ E('div', {}, sourceLabel(id)), E('small', { 'style': 'opacity:.6' }, id) ]),
				E('td', { 'class': 'td', 'data-title': '状态' }, [ s.ok ? tag('正常', 'ok') : tag('失败', 'bad') ]),
				E('td', { 'class': 'td', 'data-title': '当前提供的版本', 'style': s.ok ? '' : 'color:#dc2626' }, versions)
			]));
		});
		if (!ids.length)
			table.appendChild(E('tr', { 'class': 'tr placeholder' }, [ E('td', { 'class': 'td' }, E('em', {}, status ? '没有开启任何系统，所以没有抓取源。' : '还没有检查记录。点“立即检查”运行一次。')) ]));
		return table;
	},

	historyTable: function(rows) {
		const self = this;
		const shown = rows.filter(function(r) {
			if (self.filter === 'new') return r.type === 'NOTIFY' || r.type === 'ALSO' || r.type === 'FLOOD';
			if (self.filter === 'bad') return r.type === 'PUSH-FAIL' || r.type === 'PUSH-PARTIAL' || r.type === 'PUSH-RETRY' || r.type === 'SOURCE-DOWN' || r.type === 'SOURCE-UP' || r.type === 'ALERT';
			return true;
		}).slice(0, 200);
		// fixed height with its own scrollbar so a long history does not stretch the page
		const table = E('table', { 'class': 'table', 'id': 'arw-history', 'style': 'table-layout:fixed;width:100%' }, [
			E('tr', { 'class': 'tr table-titles' }, [ E('th', { 'class': 'th' }, '时间'), E('th', { 'class': 'th', 'style': 'width:110px' }, '事件'), E('th', { 'class': 'th' }, '内容') ])
		]);
		shown.forEach(function(r) {
			const kind = EVENTS[r.type] || [ r.type, 'info' ];
			table.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td', 'data-title': '时间', 'style': 'white-space:nowrap' }, r.time),
				E('td', { 'class': 'td', 'data-title': '事件' }, [ tag(kind[0], kind[1]) ]),
				E('td', { 'class': 'td', 'data-title': '内容', 'style': 'word-break:break-word' }, r.text)
			]));
		});
		if (!shown.length)
			table.appendChild(E('tr', { 'class': 'tr placeholder' }, [ E('td', { 'class': 'td' }, E('em', {}, rows.length ? '这个筛选条件下没有记录' : '还没有事件。发现新版本、源失败或恢复时会记在这里。')) ]));
		return E('div', { 'id': 'arw-history-scroll', 'style': 'max-height:420px;overflow-y:auto' }, table);
	},

	// Re-reads everything, but leaves the two forms alone so that typing is not interrupted.
	refresh: function() {
		const self = this;
		return this.load().then(function(data) {
			const status = parseJSON(data[0]);
			self.links = barkEntries(data[2]);
			const replace = function(id, node) { const old = document.getElementById(id); if (old) old.parentNode.replaceChild(node, old); };
			replace('arw-summary', self.summary(status, self.links, !!data[3], !!data[4], enabledSystems(data[5])));
			replace('arw-sources', self.sourceTable(status));
			replace('arw-history-scroll', self.historyTable(parseHistory(data[1])));
			const pause = document.getElementById('arw-pause');
			if (pause) pause.textContent = data[3] ? '恢复监控' : '暂停监控';
		});
	},

	output: function(title, summary, text) {
		ui.showModal(title, [
			E('p', {}, summary),
			E('pre', { 'style': 'max-height:320px;overflow:auto;white-space:pre-wrap' }, text),
			E('div', { 'class': 'right' }, [ E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, '关闭') ])
		]);
	},

	run: function(args, title, button) {
		const self = this;
		button.disabled = true;
		return fs.exec(RUN, args).then(function(res) {
			const out = ((res.stdout || '') + (res.stderr || '')).trim();
			self.output(title, res.code === 0 ? '完成。' : '完成，但有错误（退出码 ' + res.code + '）。', out || '没有输出：另一轮检查正在运行，稍后刷新即可。');
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, title + '失败：' + (err.message || err)), 'error');
		}).then(function() {
			button.disabled = false;
			return self.refresh();
		});
	},

// the keys currently typed in, normalized; null (and the bad fields marked) when one is not a Bark link
	typedEntries: function() {
		const out = [];
		let bad = false;
		document.querySelectorAll('#arw-bark-list .arw-bark-row').forEach(function(row) {
			const input = row.querySelector('.arw-key-url');
			input.style.borderColor = '';
			if (!input.value.trim()) return;
			const link = normalizeLink(input.value);
			if (!link) { input.style.borderColor = '#dc2626'; bad = true; return; }
			if (out.some(function(e) { return e.url === link; })) return;
			const systems = {};
			row.querySelectorAll('.arw-key-sys').forEach(function(box) {
				if (!box.checked) systems[box.getAttribute('data-system')] = false;
			});
			out.push({ url: link, name: row.querySelector('.arw-key-name').value.trim(), systems: systems });
		});
		return bad ? null : out;
	},

	saveBark: function(button, quiet) {
		const self = this;
		const entries = this.typedEntries();
		if (!entries) {
			ui.addNotification(null, E('p', {}, '标红的地址不是 Bark 推送链接。应形如 https://api.day.app/你的Key。'), 'error');
			return Promise.resolve(false);
		}
		button.disabled = true;
		const keys = entries.map(function(e) { return { url: e.url, name: e.name, systems: e.systems }; });
		return fs.write(ROOT + '/config.json', JSON.stringify({ bark_keys: keys }) + '\n', 384).then(function() {
			self.links = entries;
			const list = document.getElementById('arw-bark-list');
			while (list.firstChild) list.removeChild(list.firstChild);
			(entries.length ? entries : [ null ]).forEach(function(e) { list.appendChild(self.barkRow(e)); });
			if (!quiet)
				ui.addNotification(null, E('p', {}, entries.length ? '已保存 ' + entries.length + ' 个 Bark 密钥。' : '已清空 Bark 密钥，之后不会推送。'), 'info');
			return self.refresh().then(function() { return true; });
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, '保存失败：' + (err.message || err)), 'error');
			return false;
		}).then(function(ok) { button.disabled = false; return ok; });
	},

	testPush: function(button) {
		const self = this;
		const typed = this.typedEntries();
		// test what is on screen: unsaved changes are saved first
		const same = typed && JSON.stringify(typed.map(function(e) { return { url: e.url, name: e.name, systems: e.systems }; }))
			=== JSON.stringify(this.links.map(function(e) { return { url: e.url, name: e.name, systems: e.systems }; }));
		const ready = (typed && !same)
			? this.saveBark(document.getElementById('arw-bark-save'), true) : Promise.resolve(typed !== null);
		return ready.then(function(ok) {
			if (!ok) {
				if (typed === null) ui.addNotification(null, E('p', {}, '标红的地址不是 Bark 推送链接，先改正再测试。'), 'error');
				return;
			}
			button.disabled = true;
			return fs.exec(RUN, [ '--test-push' ]).then(function(res) {
				const out = ((res.stdout || '') + (res.stderr || '')).trim();
				const m = /ACCEPTED (\d+)\/(\d+)/.exec(out);
				let summary;
				if (m) summary = m[1] === m[2] ? '测试通知已发送到全部 ' + m[2] + ' 个地址，请看手机。' : m[2] + ' 个地址中只有 ' + m[1] + ' 个接受了测试通知。';
				else if (out.indexOf('no Bark link configured') >= 0) summary = '还没有保存任何 Bark 地址。';
				else summary = '测试通知没有发出去。';
				self.output('发送测试推送', summary, out || '没有输出：另一轮检查正在运行，稍后再试。');
			}).catch(function(err) {
				ui.addNotification(null, E('p', {}, '发送测试推送失败：' + (err.message || err)), 'error');
			}).then(function() { button.disabled = false; });
		});
	},

	saveSystems: function() {
		const self = this;
		const boxes = Array.prototype.slice.call(document.querySelectorAll('#arw-systems input'));
		const systems = {};
		boxes.forEach(function(box) { systems[box.getAttribute('data-system')] = box.checked; });
		boxes.forEach(function(box) { box.disabled = true; });
		return fs.write(ROOT + '/settings.json', JSON.stringify({ systems: systems }) + '\n', 384).then(function() {
			// run a check now: a system that was just switched on gets its baseline, the table follows the switches
			return fs.exec(RUN, []);
		}).then(function() {
			const on = SYSTEMS.filter(function(name) { return systems[name]; });
			ui.addNotification(null, E('p', {}, on.length ? '已保存。现在监控：' + on.join('、') + '。' : '已保存。所有系统都已关闭，不会有任何推送。'), 'info');
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, '保存失败：' + (err.message || err)), 'error');
		}).then(function() {
			boxes.forEach(function(box) { box.disabled = false; });
			return self.refresh();
		});
	},

	togglePause: function(button) {
		const self = this;
		button.disabled = true;
		return L.resolveDefault(fs.stat(ROOT + '/disabled'), null).then(function(paused) {
			return paused ? fs.remove(ROOT + '/disabled') : fs.write(ROOT + '/disabled', 'paused from LuCI\n');
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, '操作失败：' + (err.message || err)), 'error');
		}).then(function() {
			button.disabled = false;
			return self.refresh();
		});
	},

	render: function(data) {
		const self = this;
		const status = parseJSON(data[0]);
		const systems = enabledSystems(data[5]);
		this.links = barkEntries(data[2]);
		const filter = E('select', { 'class': 'cbi-input-select', 'id': 'arw-filter', 'change': function(ev) { self.filter = ev.target.value; return self.refresh(); } }, [
			E('option', { 'value': 'all' }, '全部事件'), E('option', { 'value': 'new' }, '只看新版本'), E('option', { 'value': 'bad' }, '只看异常')
		]);
		const node = E('div', {}, [
			E('h2', {}, 'Apple 更新监控'),
			E('div', { 'class': 'cbi-map-descr' }, '定时查询 Apple 的发布源，发现新的正式版、RC、开发者测试版或公测版时，通过 Bark 推送到手机；每个密钥可以单独选择接收哪些系统。'),
			this.summary(status, this.links, !!data[3], !!data[4], systems),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:8px' }, [
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'id': 'arw-check', 'click': function(ev) { return self.run([], '立即检查', ev.currentTarget); } }, '立即检查'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-dry', 'title': '完整抓取并分类，但不推送、不记录', 'click': function(ev) { return self.run([ '--dry-run' ], '试运行', ev.currentTarget); } }, '试运行（不推送）'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-pause', 'click': function(ev) { return self.togglePause(ev.currentTarget); } }, data[3] ? '恢复监控' : '暂停监控')
				])
			]),
			this.systemsSection(systems),
			this.barkSection(this.links),
			E('div', { 'class': 'cbi-section' }, [ E('h3', {}, '抓取源'), this.sourceTable(status) ]),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'style': 'display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap' }, [ E('h3', { 'style': 'margin:0' }, '事件记录'), filter ]),
				this.historyTable(parseHistory(data[1]))
			])
		]);
		poll.add(function() { return self.refresh(); }, 30);
		return node;
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
