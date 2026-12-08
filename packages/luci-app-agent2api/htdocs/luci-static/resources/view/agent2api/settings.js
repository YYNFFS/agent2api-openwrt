'use strict';
'require view';
'require form';
'require uci';
'require fs';
'require ui';

var INIT = '/etc/init.d/agent2api';

return view.extend({
	load: function() {
		return uci.load('agent2api');
	},

	render: function() {
		var m, s, o;

		m = new form.Map('agent2api', 'Agent2API',
			'AI 路由网关：把多家上游账号的额度统一成一条 OpenAI / Anthropic 兼容接口。' +
			' 修改后需要重启服务生效。');

		s = m.section(form.NamedSection, 'main', 'agent2api', '基本');
		s.anonymous = true;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', '启用',
			'关闭后开机不启动，等于停用整个插件。');
		o.rmempty = false;

		o = s.option(form.Value, 'host', '监听地址',
			'0.0.0.0 = 所有接口。WAN 侧由 OpenWrt 防火墙默认拦截，不要把 3065 映射到公网。');
		o.placeholder = '0.0.0.0';
		o.datatype = 'host';
		o.rmempty = false;

		o = s.option(form.Value, 'port', '监听端口');
		o.placeholder = '3065';
		o.datatype = 'port';
		o.rmempty = false;

		o = s.option(form.Value, 'panel_port', '面板独立端口',
			'留空 = 面板与网关同端口。填了以后主端口只留 /v1，管理面单独走这个端口。');
		o.datatype = 'port';
		o.placeholder = '（可选）';

		o = s.option(form.Value, 'data_dir', '数据目录',
			'SQLite 库、account.key、日志都在这里。闪存小的路由器建议改成 U 盘：/mnt/sda1/agent2api');
		o.placeholder = '/overlay/agent2api';
		o.rmempty = false;

		o = s.option(form.Value, 'log_file', '日志文件',
			'默认放 /tmp（内存盘）避免写闪存。留空 = 数据目录/logs/server.log');
		o.placeholder = '/tmp/log/agent2api.log';

		o = s.option(form.Flag, 'verbose', 'Debug 日志');

		s = m.section(form.NamedSection, 'main', 'agent2api', '访问控制');
		s.anonymous = true;

		o = s.option(form.Value, 'proxy_key', '网关 API Key',
			'预置一把 /v1 用的 Key，省掉在面板里创建。多把 Key 请到面板「网关 Key」页管理。');
		o.password = true;
		o.placeholder = '（留空则由面板管理）';

		o = s.option(form.Flag, 'allow_no_key', '允许无 Key 访问',
			'仅纯内网使用：打开后 /v1 不再 fail-closed。');
		o.rmempty = false;

		o = s.option(form.Flag, 'captcha', '登录人机验证');
		o.default = '1';
		o.rmempty = false;

		s = m.section(form.NamedSection, 'main', 'agent2api', '管理员预置');
		s.anonymous = true;
		s.description = '留空则第一次打开面板时在浏览器里注册。三项都填了会覆盖已注册的管理员。';

		o = s.option(form.Value, 'admin_user', '管理员用户名');
		o.placeholder = '（可选）';

		o = s.option(form.Value, 'admin_password', '管理员密码');
		o.password = true;
		o.placeholder = '（可选，启动时自动 bcrypt）';

		o = s.option(form.Value, 'admin_hash', '管理员密码哈希');
		o.password = true;
		o.placeholder = '（可选 bcrypt，优先于明文）';

		s = m.section(form.NamedSection, 'main', 'agent2api', '性能');
		s.anonymous = true;
		s.description = '小内存路由器把这两个缓存调小，能明显压低常驻内存。';

		o = s.option(form.Value, 'image_cache_mb', '图片下载缓存 (MiB)');
		o.datatype = 'uinteger';
		o.placeholder = '32';

		o = s.option(form.Value, 'image_compress_cache_mb', '图片压缩缓存 (MiB)');
		o.datatype = 'uinteger';
		o.placeholder = '32';

		s = m.section(form.NamedSection, 'main', 'agent2api', '高级');
		s.anonymous = true;

		o = s.option(form.TextValue, 'extra_env', '额外环境变量',
			'一行一个 KEY=VALUE，例如 HTTPS_PROXY=http://127.0.0.1:7890');
		o.rows = 4;
		o.placeholder = 'KEY=VALUE';

		// 保存后直接重启服务，省得用户再点一次
		var origSave = m.save;
		m.save = function() {
			return origSave.apply(this, arguments);
		};

		m.handleSaveApply = function(ev) {
			var self = this;
			return this.handleSave(ev).then(function() {
				return fs.exec(INIT, [ 'restart' ]);
			}).then(function() {
				ui.addNotification(null, E('p', {}, '已保存，服务已重启'), 'info');
			}).catch(function(e) {
				ui.addNotification(null, E('p', {}, '重启失败：' + e), 'danger');
			});
		};

		return m.render();
	}
});