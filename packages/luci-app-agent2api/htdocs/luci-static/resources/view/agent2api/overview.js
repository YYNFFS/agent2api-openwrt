'use strict';
'require view';
'require uci';
'require fs';
'require poll';
'require ui';

var INIT = '/etc/init.d/agent2api';

function serviceRunning() {
	return fs.exec(INIT, [ 'running' ])
		.then(function(r) { return r.code === 0; })
		.catch(function() { return false; });
}

function row(title, node) {
	return E('div', { 'class': 'cbi-value' }, [
		E('label', { 'class': 'cbi-value-title' }, title),
		E('div', { 'class': 'cbi-value-field' }, node)
	]);
}

return view.extend({
	load: function() {
		return Promise.all([ uci.load('agent2api'), serviceRunning() ]);
	},

	render: function(data) {
		var self = this;
		this.running = data[1];

		var host = uci.get('agent2api', 'main', 'host') || '0.0.0.0';
		var port = uci.get('agent2api', 'main', 'port') || '3065';
		var dataDir = uci.get('agent2api', 'main', 'data_dir') || '/overlay/agent2api';
		var panelUrl = window.location.protocol + '//' + window.location.hostname + ':' + port + '/';

		this.statusEl = E('span', {}, '');
		this.setStatus(this.running);

		var act = function(label, arg, cls) {
			return E('button', {
				'class': 'cbi-button ' + cls,
				'click': function(ev) {
					ev.preventDefault();
					return self.runInit(arg, label);
				}
			}, label);
		};

		return E('div', {}, [
			E('h2', {}, 'Agent2API'),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '服务状态'),
				row('运行状态', this.statusEl),
				row('监听地址', E('code', {}, host + ':' + port)),
				row('数据目录', E('code', {}, dataDir)),
				row('管理面板', E('a', { 'href': panelUrl, 'target': '_blank', 'rel': 'noopener' }, panelUrl)),
				E('div', { 'class': 'cbi-page-actions', 'style': 'display:flex;gap:8px;flex-wrap:wrap' }, [
					act('启动', 'start', 'cbi-button-apply'),
					act('停止', 'stop', 'cbi-button-reset'),
					act('重启', 'restart', 'cbi-button-action'),
					act('开机自启', 'enable', 'cbi-button-action'),
					act('取消自启', 'disable', 'cbi-button-reset')
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '客户端接入'),
				E('p', {}, '任何支持 OpenAI 协议的客户端（Cursor / Claude Code / DSH / ChatBox 等）填：'),
				E('pre', { 'style': 'font-size:12px;overflow:auto;white-space:pre-wrap' },
					'BASE_URL = ' + panelUrl + 'v1\n' +
					'API_KEY  = 面板「网关 Key」页创建的那把'),
				E('p', { 'class': 'cbi-value-description' },
					'没有创建 Key 之前 /v1/* 会拒绝服务（fail-closed），需要先打开面板完成首次注册。')
			])
		]);
	},

	setStatus: function(running) {
		if (!this.statusEl) return;
		this.statusEl.innerHTML = '';
		this.statusEl.appendChild(E('span', {
			'style': 'font-weight:bold;color:' + (running ? '#3c9' : '#d44')
		}, running ? '● 运行中' : '○ 未运行'));
	},

	runInit: function(arg, label) {
		var self = this;
		ui.showModal(null, [ E('p', { 'class': 'spinning' }, label + '…') ]);
		return fs.exec(INIT, [ arg ]).then(function(r) {
			ui.hideModal();
			if (r.code !== 0)
				ui.addNotification(null, E('p', {}, arg + ' 失败：' + (r.stderr || r.stdout || ('exit ' + r.code))), 'danger');
			else
				ui.addNotification(null, E('p', {}, label + ' 完成'), 'info');
			return new Promise(function(res) { setTimeout(res, 1200); });
		}).then(function() {
			return serviceRunning();
		}).then(function(running) {
			self.running = running;
			self.setStatus(running);
		});
	},

});