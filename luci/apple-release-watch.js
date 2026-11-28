'use strict';
'require view';
'require fs';
'require ui';
'require poll';

// LuCI page for the Apple release watcher. It only reads the status and history files the watcher
// writes, and starts run.sh; the Bark key is written but never read back.
const ROOT = '/root/apple-release-watch';
const STATUS = '/tmp/apple-release-watch/status.json';
const RUN = ROOT + '/run.sh';

function sourceLabel(id) {
	if (id === 'apple-releases') return 'Apple 开发者发布页（RSS）';
	if (id === 'iOS-alternate-release') return 'iOS 上一代正式版';
	let m = /^(iOS|macOS)-release$/.exec(id);
	if (m) return m[1] + ' 正式版';
	m = /^(iOS|macOS)-(developer|public)-(\d+)$/.exec(id);
	if (m) return m[1] + ' ' + m[3] + (m[2] === 'developer' ? ' 开发者测试版' : ' 公测版');
	return id;
}

function sourceRank(id) {
	const fixed = [ 'apple-releases', 'iOS-release', 'iOS-alternate-release', 'macOS-release' ].indexOf(id);
	if (fixed >= 0) return [ 0, fixed, 0 ];
	const m = /^(iOS|macOS)-(developer|public)-(\d+)$/.exec(id);
	return m ? [ m[1] === 'iOS' ? 1 : 2, -Number(m[3]), m[2] === 'developer' ? 0 : 1 ] : [ 3, 0, 0 ];
}

function parseStatus(text) {
	try { const v = JSON.parse(text || ''); return (v && typeof v === 'object') ? v : null; } catch (e) { return null; }
}

const EVENTS = {
	'NOTIFY': [ '新版本', 'new' ], 'ALSO': [ '其他源确认', 'info' ], 'PUSH-FAIL': [ '推送失败', 'bad' ],
	'SOURCE-DOWN': [ '源失败', 'bad' ], 'SOURCE-UP': [ '源恢复', 'ok' ], 'ALERT': [ '告警', 'bad' ], 'MIGRATED': [ '升级', 'info' ]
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

	load: function() {
		return Promise.all([
			L.resolveDefault(fs.read(STATUS), ''),
			L.resolveDefault(fs.read(ROOT + '/history.log'), ''),
			L.resolveDefault(fs.stat(ROOT + '/config.json'), null),
			L.resolveDefault(fs.stat(ROOT + '/disabled'), null),
			L.resolveDefault(fs.stat(RUN), null)
		]);
	},

	summary: function(status, configured, paused, installed) {
		const sources = status ? Object.keys(status.sources || {}) : [];
		const failed = sources.filter(function(id) { return !status.sources[id].ok; });
		const cells = [
			[ '监控状态', !installed ? tag('未安装', 'bad') : paused ? tag('已暂停', 'warn') : tag('运行中', 'ok'),
			  '北京时间 00–08 点每分钟检查，其余时间每 5 分钟' ],
			[ '最近一次检查', status ? status.finished_at || status.checked_at : '还没有记录',
			  status ? '耗时 ' + (status.duration != null ? status.duration : '?') + ' 秒' + (status.retried ? '，重试 ' + status.retried.length + ' 个源' : '') : '安装后的第一次检查会建立基线，不推送' ],
			[ '抓取源', status ? (sources.length - failed.length) + ' / ' + sources.length + ' 正常' : '—',
			  failed.length ? '失败：' + failed.map(sourceLabel).join('、') : status ? '全部可用' : '' ],
			[ 'Bark 推送', configured ? tag('已配置', 'ok') : tag('未配置', 'bad'), configured ? 'Key 保存在路由器上，这里不显示' : '填写 Bark Key 后才会推送' ]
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

	sourceTable: function(status) {
		const table = E('table', { 'class': 'table', 'id': 'arw-sources' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, '抓取源'), E('th', { 'class': 'th' }, '状态'), E('th', { 'class': 'th' }, '当前提供的版本')
			])
		]);
		const ids = status ? Object.keys(status.sources || {}) : [];
		ids.sort(function(a, b) {
			const x = sourceRank(a), y = sourceRank(b);
			return x[0] - y[0] || x[1] - y[1] || x[2] - y[2] || a.localeCompare(b);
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
			table.appendChild(E('tr', { 'class': 'tr placeholder' }, [ E('td', { 'class': 'td' }, E('em', {}, '还没有检查记录。点“立即检查”运行一次。')) ]));
		return table;
	},

	historyTable: function(rows) {
		const self = this;
		const shown = rows.filter(function(r) {
			if (self.filter === 'new') return r.type === 'NOTIFY' || r.type === 'ALSO';
			if (self.filter === 'bad') return r.type === 'PUSH-FAIL' || r.type === 'SOURCE-DOWN' || r.type === 'SOURCE-UP' || r.type === 'ALERT';
			return true;
		}).slice(0, 200);
		const table = E('table', { 'class': 'table', 'id': 'arw-history' }, [
			E('tr', { 'class': 'tr table-titles' }, [ E('th', { 'class': 'th' }, '时间'), E('th', { 'class': 'th' }, '事件'), E('th', { 'class': 'th' }, '内容') ])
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
		return table;
	},

	refresh: function() {
		const self = this;
		return this.load().then(function(data) {
			const status = parseStatus(data[0]);
			const replace = function(id, node) { const old = document.getElementById(id); if (old) old.parentNode.replaceChild(node, old); };
			replace('arw-summary', self.summary(status, !!data[2], !!data[3], !!data[4]));
			replace('arw-sources', self.sourceTable(status));
			replace('arw-history', self.historyTable(parseHistory(data[1])));
			const pause = document.getElementById('arw-pause');
			if (pause) pause.textContent = data[3] ? '恢复监控' : '暂停监控';
		});
	},

	run: function(args, title, button) {
		const self = this;
		button.disabled = true;
		return fs.exec(RUN, args).then(function(res) {
			const out = ((res.stdout || '') + (res.stderr || '')).trim();
			ui.showModal(title, [
				E('p', {}, res.code === 0 ? '完成。' : '完成，但有错误（退出码 ' + res.code + '）。'),
				E('pre', { 'style': 'max-height:320px;overflow:auto;white-space:pre-wrap' }, out || '没有输出：另一轮检查正在运行，稍后刷新即可。'),
				E('div', { 'class': 'right' }, [ E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, '关闭') ])
			]);
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, title + '失败：' + (err.message || err)), 'error');
		}).then(function() {
			button.disabled = false;
			return self.refresh();
		});
	},

	saveKey: function() {
		const self = this;
		const input = E('input', { 'type': 'password', 'class': 'cbi-input-text', 'style': 'width:100%', 'placeholder': 'Bark App 里显示的设备 Key', 'autocomplete': 'off' });
		ui.showModal('设置 Bark Key', [
			E('p', {}, '新版本通知会推送到这个 Bark 设备。Key 只写入路由器上的 config.json，保存后不会再显示。'),
			input,
			E('div', { 'class': 'right', 'style': 'margin-top:12px' }, [
				E('button', { 'class': 'btn cbi-button', 'click': ui.hideModal }, '取消'), ' ',
				E('button', { 'class': 'btn cbi-button cbi-button-positive', 'click': function() {
					const key = input.value.trim();
					if (!/^[A-Za-z0-9_-]{9,64}$/.test(key)) {
						input.style.borderColor = '#dc2626';
						return;
					}
					return fs.write(ROOT + '/config.json', JSON.stringify({ bark_key: key }) + '\n', 384).then(function() {
						ui.hideModal();
						ui.addNotification(null, E('p', {}, 'Bark Key 已保存。可以点“发送测试推送”确认手机能收到。'), 'info');
						return self.refresh();
					}).catch(function(err) {
						ui.hideModal();
						ui.addNotification(null, E('p', {}, '保存失败：' + (err.message || err)), 'error');
					});
				} }, '保存')
			])
		]);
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
		const status = parseStatus(data[0]);
		const filter = E('select', { 'class': 'cbi-input-select', 'id': 'arw-filter', 'change': function(ev) { self.filter = ev.target.value; return self.refresh(); } }, [
			E('option', { 'value': 'all' }, '全部事件'), E('option', { 'value': 'new' }, '只看新版本'), E('option', { 'value': 'bad' }, '只看异常')
		]);
		const node = E('div', {}, [
			E('h2', {}, 'Apple 更新监控'),
			E('div', { 'class': 'cbi-map-descr' }, '定时查询 Apple 的发布源，发现 iOS / macOS 新的正式版、RC、开发者测试版或公测版时，通过 Bark 推送到手机。'),
			this.summary(status, !!data[2], !!data[3], !!data[4]),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:8px' }, [
					E('button', { 'class': 'btn cbi-button cbi-button-action', 'id': 'arw-check', 'click': function(ev) { return self.run([], '立即检查', ev.currentTarget); } }, '立即检查'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-dry', 'title': '完整抓取并分类，但不推送、不记录', 'click': function(ev) { return self.run([ '--dry-run' ], '试运行', ev.currentTarget); } }, '试运行（不推送）'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-test', 'click': function(ev) { return self.run([ '--test-push' ], '发送测试推送', ev.currentTarget); } }, '发送测试推送'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-key', 'click': function() { return self.saveKey(); } }, '设置 Bark Key'),
					E('button', { 'class': 'btn cbi-button', 'id': 'arw-pause', 'click': function(ev) { return self.togglePause(ev.currentTarget); } }, data[3] ? '恢复监控' : '暂停监控')
				])
			]),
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
