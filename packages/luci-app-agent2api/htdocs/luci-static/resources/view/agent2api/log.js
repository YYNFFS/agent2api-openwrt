'use strict';
'require view';
'require uci';
'require fs';
'require poll';
'require ui';

var DEFAULT_LOG = '/tmp/log/agent2api.log';

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('agent2api'),
			uci.get('agent2api', 'main', 'log_file') || DEFAULT_LOG
		]);
	},

	render: function(data) {
		var self = this;
		this.logfile = data[1] || DEFAULT_LOG;

		this.out = E('pre', {
			'style': 'max-height:60vh;overflow:auto;font-size:12px;white-space:pre-wrap;word-break:break-all;margin:0'
		}, '读取中…');

		function refresh() {
			return fs.read_direct(self.logfile, 'text')
				.then(function(txt) {
					self.out.textContent = txt || '（日志为空）';
					self.out.scrollTop = self.out.scrollHeight;
				})
				.catch(function(e) {
					self.out.textContent = '读取失败：' + self.logfile + '\n' + e +
						'\n\n提示：日志路径在「设置 → 日志文件」里，默认 /tmp/log/agent2api.log';
				});
		}

		poll.add(refresh, 5);

		return E('div', {}, [
			E('h2', {}, 'Agent2API 日志'),
			E('div', { 'class': 'cbi-section' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, '日志文件'),
					E('div', { 'class': 'cbi-value-field' }, E('code', {}, this.logfile))
				]),
				E('div', { 'class': 'cbi-page-actions', 'style': 'display:flex;gap:8px' }, [
					E('button', {
						'class': 'cbi-button cbi-button-action',
						'click': function(ev) {
							ev.preventDefault();
							refresh();
						}
					}, '刷新'),
					E('button', {
						'class': 'cbi-button cbi-button-reset',
						'click': function(ev) {
							ev.preventDefault();
							fs.write(self.logfile, '').then(function() {
								return refresh();
							}).catch(function(e) {
								ui.addNotification(null, E('p', {}, '清空失败：' + e), 'danger');
							});
						}
					}, '清空')
				])
			]),
			E('div', { 'class': 'cbi-section' }, [ this.out ])
		]);
	}
});