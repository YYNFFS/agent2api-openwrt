'use strict';
'require view';
'require form';
'require uci';
'require fs';
'require ui';
'require poll';

function parseStatus(res) {
	try {
		return JSON.parse((((res || {}).stdout) || '').trim() || '{}');
	} catch (e) {
		return {};
	}
}

function panelUrl(port) {
	var host = (window.location && window.location.hostname) || '192.168.1.1';
	return 'http://' + host + ':' + (port || '3065') + '/';
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('agent2api'),
			L.resolveDefault(fs.exec('/usr/libexec/agent2api/status'), null)
		]);
	},

	render: function(data) {
		var stat = parseStatus(data[1]);

		var vState = E('span', {});
		var vVersion = E('span', {});
		var vListen = E('span', {});
		var vRss = E('span', {});
		var vPanel = E('a', { 'target': '_blank', 'rel': 'noreferrer' }, [ '-' ]);
		var vMem = E('span', {});

		var row = function(label, node) {
			return E('div', { 'class': 'tr' }, [
				E('div', { 'class': 'td left', 'style': 'width:33%' }, [ label ]),
				E('div', { 'class': 'td left' }, [ node ])
			]);
		};

		var paint = function(s) {
			var running = (s.running === 1 || s.running === '1');
			vState.textContent = '';
			vState.appendChild(E('span', {
				'style': 'font-weight:bold;color:' + (running ? '#2e7d32' : '#c62828')
			}, [ running ? _('运行中') : _('已停止') ]));

			vVersion.textContent = s.version || '-';
			vListen.textContent = s.panel_port
				? _('网关 %s ／ 面板 %s').format(s.port, s.panel_port)
				: (s.port || '-');
			vRss.textContent = s.rss_kb
				? (Math.round(parseInt(s.rss_kb, 10) / 1024) + ' MiB')
				: '-';
			vMem.textContent = s.mem_available_kb
				? (Math.round(parseInt(s.mem_available_kb, 10) / 1024) + ' MiB')
				: '-';

			var url = panelUrl(s.port);
			vPanel.href = url;
			vPanel.textContent = url;
		};
		paint(stat);

		var reloadStatus = function() {
			return L.resolveDefault(fs.exec('/usr/libexec/agent2api/status'), null)
				.then(function(res) {
					if (res)
						paint(parseStatus(res));
				});
		};

		var runInit = function(action) {
			return fs.exec('/etc/init.d/agent2api', [ action ])
				.then(function() {
					return new Promise(function(resolve) { window.setTimeout(resolve, 2500); });
				})
				.then(reloadStatus)
				.catch(function(err) {
					ui.addNotification(null, E('p', {}, [ _('操作失败：%s').format(err) ]), 'danger');
				});
		};

		var actions = E('div', { 'class': 'cbi-page-actions' }, [
			E('button', {
				'class': 'cbi-button cbi-button-apply',
				'click': ui.createHandlerFn(this, function() { return runInit('restart'); })
			}, [ _('启动 / 重启') ]),
			E('button', {
				'class': 'cbi-button cbi-button-reset',
				'click': ui.createHandlerFn(this, function() { return runInit('stop'); })
			}, [ _('停止') ]),
			E('a', {
				'class': 'cbi-button',
				'href': panelUrl(stat.port),
				'target': '_blank',
				'rel': 'noreferrer'
			}, [ _('打开面板') ])
		]);

		var statusSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, [ _('运行状态') ]),
			E('div', { 'class': 'table' }, [
				row(_('服务'), vState),
				row(_('版本'), vVersion),
				row(_('监听'), vListen),
				row(_('进程内存'), vRss),
				row(_('可用内存'), vMem),
				row(_('面板地址'), vPanel)
			]),
			actions,
			E('div', { 'class': 'cbi-section-descr' }, [
				_('首次使用：打开面板注册管理员 → 在「网关 Key」页创建一把 Key → 客户端 base_url 填 http://路由器IP:端口/v1。未创建 Key 之前 /v1/* 会拒绝服务。')
			])
		]);

		var m = new form.Map('agent2api', _('Agent2API 网关'),
			_('AI 路由网关：把多家上游统一成 OpenAI / Anthropic 兼容接口，带模型映射、账号路由与请求报表。改动保存后会重启服务。'));

		var s = m.section(form.NamedSection, 'main', 'agent2api', _('基本设置'));
		s.anonymous = true;

		var o = s.option(form.Flag, 'enabled', _('启用'),
			_('关闭后不启动、不占内存；开机也不会拉起'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'host', _('监听地址'),
			_('0.0.0.0 = 所有网卡（LAN 可访问）；127.0.0.1 = 只有路由器本机可访问（前面挂反代时用）'));
		o.default = '0.0.0.0';
		o.rmempty = false;
		o.placeholder = '0.0.0.0';

		o = s.option(form.Value, 'port', _('网关端口'),
			_('OpenAI 兼容入口 http://路由器IP:端口/v1，也是面板默认端口；别和 uhttpd 的 80/443 撞'));
		o.default = '3065';
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'panel_port', _('面板独立端口'),
			_('留空 = 面板与网关同端口；填了就只在该端口提供管理面，主端口只留 /v1'));
		o.datatype = 'port';
		o.placeholder = '留空';

		o = s.option(form.Value, 'data_dir', _('数据目录'),
			_('SQLite 库 agent2api.db 就在这里，必须可写且重启后保留。高频使用建议指到 U 盘挂载点（如 /mnt/sda1/agent2api）省闪存'));
		o.default = '/etc/agent2api';
		o.rmempty = false;

		o = s.option(form.Value, 'run_user', _('运行用户'),
			_('默认降权到 agent2api；填 root = 以 root 运行（不推荐）'));
		o.default = 'agent2api';
		o.placeholder = 'agent2api';

		o = s.option(form.Flag, 'captcha', _('登录人机验证'),
			_('ALTCHA，本地计算，不依赖外部服务'));
		o.default = '1';
		o.rmempty = false;

		s = m.section(form.NamedSection, 'main', 'agent2api', _('鉴权'));
		s.anonymous = true;

		o = s.option(form.Value, 'api_key', _('预置网关 Key'),
			_('启动时注入一把通用 Key，跳过「进面板手动创建第一把」。明文存在 /etc/config/agent2api，注意权限；不带模型白名单'));
		o.password = true;
		o.placeholder = 'sk-a2a-...';

		o = s.option(form.Value, 'admin_user', _('预置管理员账号'),
			_('留空 = 首次打开面板时自己注册（推荐）；填了就走无人值守登录，跳过注册窗口期'));
		o.placeholder = 'admin';

		o = s.option(form.Value, 'admin_password', _('预置管理员密码'),
			_('明文即可，启动时自动转 bcrypt，库里只存哈希'));
		o.password = true;

		o = s.option(form.Flag, 'allow_no_key', _('允许无 Key 访问 /v1'),
			_('危险：关闭鉴权闸门，任何能连到端口的人都能用你的上游账号。纯内网自用才开'));
		o.default = '0';
		o.rmempty = false;

		s = m.section(form.NamedSection, 'main', 'agent2api', _('高级'));
		s.anonymous = true;

		o = s.option(form.Value, 'ui_dir', _('面板目录'),
			_('包内自带 /usr/share/agent2api/ui，换自建界面时才改'));
		o.default = '/usr/share/agent2api/ui';
		o.rmempty = false;

		o = s.option(form.Value, 'log_file', _('文件日志'),
			_('留空 = 只进 syslog（logread -e agent2api），推荐。填了会写盘，请指到 /var/log（内存）或 U 盘'));
		o.placeholder = '留空 = syslog';

		o = s.option(form.Value, 'nice', _('进程优先级'),
			_('nice 值，-20..19；默认 0'));
		o.default = '0';
		o.datatype = 'range(-20,19)';

		o = s.option(form.Flag, 'verbose', _('调试日志'),
			_('记录 debug 级日志，排障时再开，平时会写库'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.DynamicList, 'extra_env', _('附加环境变量'),
			_('每行一条 KEY=VALUE，直接作为进程环境变量。例：AGENT2API_IMAGE_CACHE_MB=64'));
		o.placeholder = 'AGENT2API_IMAGE_CACHE_MB=64';

		poll.add(reloadStatus, 5);

		return m.render().then(function(mapNode) {
			return E('div', {}, [ statusSection, mapNode ]);
		});
	}
});
