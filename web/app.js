(() => {
  'use strict';
  const token = document.querySelector('meta[name="tg-local-token"]').content;
  const $ = (id) => document.getElementById(id);
  const stateNames = { idle: '就绪', running: '下载中', stopping: '停止中', stopped: '已停止', completed: '已完成', failed: '失败' };
  let logCleared = false;
  let backgroundReady = false;
  let lastProgress = {};
  let appearanceSaveTimer = null;

  async function api(path, options = {}) {
    const headers = { ...(options.headers || {}) };
    if (options.method && options.method !== 'GET') headers['X-TG-Token'] = token;
    if (options.body) headers['Content-Type'] = 'application/json; charset=utf-8';
    const response = await fetch(path, { ...options, headers });
    const data = await response.json();
    if (!response.ok || data.ok === false) throw new Error(data.error || `请求失败：${response.status}`);
    return data;
  }

  function selectedMode() {
    return document.querySelector('input[name="mode"]:checked').value;
  }

  function updateMode() {
    const isChannel = selectedMode() === 'channel';
    $('linksModeLabel').classList.toggle('active', !isChannel);
    $('channelModeLabel').classList.toggle('active', isChannel);
    $('scopeFields').classList.toggle('hidden', !isChannel);
    $('targetLabel').textContent = isChannel ? '频道或群组' : 'Telegram 消息链接';
    $('target').placeholder = isChannel
      ? '@channelname 或 https://t.me/channelname'
      : '每行一条，例如：\nhttps://t.me/channelname/123\nhttps://t.me/c/1234567890/456';
    $('targetHelp').textContent = isChannel
      ? '整频道模式会先扫描媒体索引，再开始下载。一次填写一个频道。'
      : '账号必须能在 Telegram 客户端中打开这条消息。支持视频、图片、音频和文档。';
  }

  function updateScope() {
    const needsValue = $('scopeMode').value !== 'all';
    $('scopeValue').disabled = !needsValue;
    if (!needsValue) $('scopeValue').value = '';
  }

  function updateLoginGuide() {
    const method = $('loginMethod').value;
    const guides = {
      desktop: '标准安装会按当前系统用户自动寻找，不绑定本机用户名。便携版或自定义位置可在下方填写目录；商店版可能无法导入。英文询问是否注销桌面端时建议输入 n。',
      qr: '手机 Telegram：设置 → 设备 → 连接桌面设备，扫描命令行中的二维码。若出现 Enter 2FA Password，请输入两步验证密码。',
      code: 'Enter your phone number = 带国家区号的手机号；Enter Code = Telegram 客户端收到的验证码；Enter 2FA Password = 两步验证密码。'
    };
    $('loginGuide').textContent = guides[method];
    $('desktopPathField').classList.toggle('hidden', method !== 'desktop');
  }

  function formPayload() {
    return {
      mode: selectedMode(),
      target: $('target').value,
      scopeMode: $('scopeMode').value,
      scopeValue: $('scopeValue').value,
      outputDirectory: $('outputDirectory').value,
      proxy: $('proxy').value,
      extensions: $('extensions').value,
      pool: Number($('pool').value),
      threads: Number($('threads').value),
      concurrentFiles: Number($('concurrentFiles').value),
      autoOrganize: $('autoOrganize').checked,
      smartNaming: $('smartNaming').checked,
      inspectLinks: $('inspectLinks').checked,
      safetyMode: $('safetyMode').checked,
      skipSame: $('skipSame').checked,
      groupAlbums: $('groupAlbums').checked,
      takeout: $('takeout').checked
    };
  }

  function applyConfig(config) {
    for (const id of ['outputDirectory', 'proxy', 'pool', 'threads', 'concurrentFiles']) {
      if (config[id] !== undefined && config[id] !== null) $(id).value = config[id];
    }
    for (const id of ['autoOrganize', 'smartNaming', 'inspectLinks', 'safetyMode', 'skipSame', 'groupAlbums', 'takeout']) {
      if (config[id] !== undefined && config[id] !== null) $(id).checked = Boolean(config[id]);
    }
    applyBackground(Boolean(config.backgroundReady));
    applyAppearance(config.appearance || {});
  }

  function appearancePayload() {
    return {
      panelOpacity: Number($('panelOpacity').value),
      glassBlur: Number($('glassBlur').value),
      backgroundDim: Number($('backgroundDim').value)
    };
  }

  function applyAppearance(settings = {}) {
    const values = {
      panelOpacity: Number(settings.panelOpacity ?? 76),
      glassBlur: Number(settings.glassBlur ?? 22),
      backgroundDim: Number(settings.backgroundDim ?? 62)
    };
    $('panelOpacity').value = values.panelOpacity;
    $('glassBlur').value = values.glassBlur;
    $('backgroundDim').value = values.backgroundDim;
    $('panelOpacityValue').textContent = `${values.panelOpacity}%`;
    $('glassBlurValue').textContent = `${values.glassBlur}px`;
    $('backgroundDimValue').textContent = `${values.backgroundDim}%`;
    document.documentElement.style.setProperty('--glass-opacity', (values.panelOpacity / 100).toFixed(2));
    document.documentElement.style.setProperty('--glass-blur', `${values.glassBlur}px`);
    document.documentElement.style.setProperty('--background-dim', (values.backgroundDim / 100).toFixed(2));
  }

  function queueAppearanceSave() {
    applyAppearance(appearancePayload());
    window.clearTimeout(appearanceSaveTimer);
    appearanceSaveTimer = window.setTimeout(async () => {
      try { await api('/api/appearance', { method: 'POST', body: JSON.stringify(appearancePayload()) }); }
      catch (error) { $('formError').textContent = error.message; }
    }, 260);
  }

  function applyBackground(ready) {
    backgroundReady = ready;
    document.body.classList.toggle('custom-background', ready);
    if (ready) {
      document.documentElement.style.setProperty('--custom-background', `url("/api/background?v=${Date.now()}")`);
    } else {
      document.documentElement.style.removeProperty('--custom-background');
    }
    $('clearBackgroundButton').disabled = !ready;
  }

  function formatBytes(value, suffix = '') {
    const bytes = Number(value) || 0;
    if (bytes <= 0) return `0 B${suffix}`;
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    const index = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
    const amount = bytes / Math.pow(1024, index);
    return `${amount >= 100 || index === 0 ? amount.toFixed(0) : amount.toFixed(1)} ${units[index]}${suffix}`;
  }

  function formatDuration(seconds) {
    if (seconds === null || seconds === undefined || !Number.isFinite(Number(seconds))) return '—';
    const value = Math.max(0, Math.round(Number(seconds)));
    if (value < 60) return `${value} 秒`;
    if (value < 3600) return `${Math.floor(value / 60)} 分 ${value % 60} 秒`;
    return `${Math.floor(value / 3600)} 小时 ${Math.floor((value % 3600) / 60)} 分`;
  }

  function cleanLog(text) {
    return String(text || '')
      .replace(/\u001b\[[0-9;?]*[ -/]*[@-~]/g, '')
      .split(/\r?\n/)
      .filter((line) => !/\d{1,3}(?:\.\d+)?%\s+\[[^\]]*\]\s+\[[^\]]*\/s\]/.test(line))
      .join('\n')
      .trim();
  }

  function renderProgress(progress = {}, running = false) {
    lastProgress = progress;
    const percent = Math.max(0, Math.min(100, Number(progress.percent) || 0));
    const expected = Number(progress.expectedFiles) || 0;
    const discovered = Number(progress.discoveredFiles) || 0;
    const completed = Number(progress.completedFiles) || 0;
    const skipped = Number(progress.skippedFiles) || 0;
    const failed = Number(progress.failedFiles) || 0;
    const handled = Number(progress.handledFiles) || (completed + skipped);
    const totalKnown = Boolean(progress.totalKnown);
    $('progressPhase').textContent = progress.phaseLabel || (running ? '正在准备任务' : '尚未开始下载');
    $('progressBasis').textContent = totalKnown
      ? '真实字节总进度'
      : (running ? '正在发现媒体 · 总大小会持续校准' : '任务总览');
    $('overallPercent').textContent = `${percent.toFixed(percent % 1 ? 1 : 0)}%`;
    $('overallProgressBar').style.width = `${percent}%`;
    $('overallProgressBar').classList.toggle('estimating', running && !totalKnown);
    $('totalSizeText').textContent = totalKnown
      ? `总大小：${formatBytes(progress.totalBytes)}`
      : (running ? `已发现大小：${formatBytes(progress.totalBytes)}（计算中）` : '总大小：等待任务');
    $('downloadedSizeText').textContent = `已下载：${formatBytes(progress.downloadedBytes)}`;
    $('speedText').textContent = formatBytes(progress.speedBytesPerSecond, '/s');
    $('etaText').textContent = totalKnown ? formatDuration(progress.etaSeconds) : '计算中';
    $('fileCountText').textContent = `${handled} / ${expected || discovered}`;
    $('discoveryText').textContent = expected
      ? `已列出 ${discovered} 个，任务预计 ${expected} 个`
      : (running ? `已发现 ${discovered} 个` : '等待发现媒体');

    const warnings = Array.isArray(progress.warnings) ? progress.warnings.filter(Boolean) : [];
    $('progressWarning').classList.toggle('hidden', warnings.length === 0);
    $('progressWarning').textContent = warnings.join(' ');
    $('fileListSummary').textContent = discovered
      ? `${discovered} 个文件 · 完成 ${completed}${skipped ? ` · 跳过 ${skipped}` : ''}${failed ? ` · 失败 ${failed}` : ''}${progress.fileListTruncated ? ' · 仅显示前 500 个' : ''}`
      : '尚无文件';

    const container = $('currentItems');
    const previousScrollTop = container.scrollTop;
    const wasNearBottom = container.scrollHeight - container.clientHeight - container.scrollTop < 36;
    container.replaceChildren();
    const allItems = Array.isArray(progress.files) ? progress.files : (Array.isArray(progress.currentItems) ? progress.currentItems : (progress.currentItems ? [progress.currentItems] : []));
    const filter = $('fileFilter').value;
    const items = allItems.filter((item) => {
      if (filter === 'completed') return ['completed', 'skipped'].includes(item.status);
      if (filter === 'failed') return item.status === 'failed';
      if (filter === 'active') return !['completed', 'skipped', 'failed'].includes(item.status);
      return true;
    });
    if (!items.length) {
      const empty = document.createElement('div');
      empty.className = 'empty-progress';
      empty.textContent = allItems.length ? '当前筛选条件下没有文件。' : '任务开始后会在这里保留全部已发现文件，而不是完成一个就消失。';
      container.appendChild(empty);
      return;
    }
    items.forEach((item) => {
      const card = document.createElement('article');
      card.className = `file-progress-card ${item.status || 'queued'}`;
      const heading = document.createElement('div');
      heading.className = 'file-progress-heading';
      const names = document.createElement('div');
      const title = document.createElement('strong');
      title.textContent = item.displayName || item.fileName || '正在解析文件名';
      title.title = item.displayName || item.fileName || '';
      const source = document.createElement('small');
      source.textContent = `${item.sourceTitle || 'Telegram 媒体'}${item.messageId ? ` · 消息 ${item.messageId}` : ''}`;
      names.append(title, source);
      const pct = document.createElement('b');
      const statusLabels = { queued: '等待', downloading: `${(Number(item.percent) || 0).toFixed(1)}%`, finishing: '收尾', completed: '完成', skipped: '已跳过', failed: '失败' };
      pct.textContent = statusLabels[item.status] || `${(Number(item.percent) || 0).toFixed(1)}%`;
      heading.append(names, pct);
      const track = document.createElement('div');
      track.className = 'progress-track file-track';
      const fill = document.createElement('div');
      fill.className = 'progress-fill';
      fill.style.width = `${Math.max(0, Math.min(100, Number(item.percent) || 0))}%`;
      track.appendChild(fill);
      const meta = document.createElement('div');
      meta.className = 'file-progress-meta';
      const mime = item.mimeType ? ` · ${item.mimeType}` : '';
      meta.textContent = item.status === 'queued'
        ? `预计大小 ${item.totalBytes ? formatBytes(item.totalBytes) : '待解析'}${mime}`
        : `${formatBytes(item.downloadedBytes)} / ${item.totalBytes ? formatBytes(item.totalBytes) : '计算中'} · ${formatBytes(item.speedBytesPerSecond, '/s')}${mime}`;
      card.append(heading, track, meta);
      container.appendChild(card);
    });
    if (wasNearBottom) container.scrollTop = container.scrollHeight;
    else container.scrollTop = previousScrollTop;
  }

  function renderStatus(status) {
    const state = status.state || 'idle';
    const running = Boolean(status.running);
    $('statusBadge').className = `status-badge ${state}`;
    $('statusBadge').textContent = stateNames[state] || state;
    $('taskStatus').textContent = running ? `运行中 · PID ${status.serverPid}` : (stateNames[state] || '未运行');
    $('currentOutput').textContent = status.outputDirectory || '—';
    $('startButton').disabled = running || Boolean(status.loginInProgress);
    $('stopButton').disabled = !running;
    $('loginButton').disabled = running || Boolean(status.loginInProgress);
    renderProgress(status.progress || {}, running || status.progress?.state === 'running');
    if (status.loginReady) {
      $('loginStatusTitle').textContent = status.loginVerified ? 'Telegram Desktop 账号已导入并验证' : 'Telegram 账号已导入';
      $('loginStatusText').innerHTML = '现在可以直接下载；登录态保存在工作区的 <code>data\\tdl</code>。';
      $('loginButton').textContent = '重新登录 / 切换账号';
    } else {
      $('loginStatusTitle').textContent = '首次使用，先登录 Telegram';
      $('loginStatusText').innerHTML = '推荐读取当前桌面端；登录态只保存在工作区的 <code>data\\tdl</code>。';
      $('loginButton').textContent = '打开登录窗口';
    }
    if (!logCleared && status.log) {
      const box = $('logBox');
      const readableLog = cleanLog(status.log) || '暂无需要显示的排障信息。';
      if (box.textContent !== readableLog) {
        box.textContent = readableLog;
        box.scrollTop = box.scrollHeight;
      }
    }
  }

  async function pollStatus() {
    try {
      const status = await api('/api/status');
      $('serverStatus').textContent = '在线';
      renderStatus(status);
    } catch (error) {
      $('serverStatus').textContent = '离线';
      $('formError').textContent = error.message;
    }
  }

  document.querySelectorAll('input[name="mode"]').forEach((radio) => radio.addEventListener('change', updateMode));
  $('scopeMode').addEventListener('change', updateScope);
  $('loginMethod').addEventListener('change', updateLoginGuide);
  $('fileFilter').addEventListener('change', () => renderProgress(lastProgress, Boolean(lastProgress && lastProgress.state === 'running')));
  for (const id of ['panelOpacity', 'glassBlur', 'backgroundDim']) $(id).addEventListener('input', queueAppearanceSave);
  $('resetAppearanceButton').addEventListener('click', () => { applyAppearance({ panelOpacity: 76, glassBlur: 22, backgroundDim: 62 }); queueAppearanceSave(); });

  $('loginButton').addEventListener('click', async () => {
    try {
      $('formError').textContent = '';
      const result = await api('/api/login', {
        method: 'POST',
        body: JSON.stringify({
          method: $('loginMethod').value,
          proxy: $('proxy').value,
          desktopPath: $('desktopPath').value
        })
      });
      $('formError').textContent = result.message;
      $('formError').classList.add('success');
    } catch (error) {
      $('formError').classList.remove('success');
      $('formError').textContent = error.message;
    }
  });

  $('startButton').addEventListener('click', async () => {
    try {
      $('formError').classList.remove('success');
      $('formError').textContent = '';
      logCleared = false;
      $('logBox').textContent = '任务正在启动…';
      const status = await api('/api/start', { method: 'POST', body: JSON.stringify(formPayload()) });
      renderStatus(status);
    } catch (error) {
      $('formError').textContent = error.message;
    }
  });

  $('stopButton').addEventListener('click', async () => {
    if (!window.confirm('确认停止当前下载任务？未完成文件可在下次继续。')) return;
    try { await api('/api/stop', { method: 'POST', body: '{}' }); await pollStatus(); }
    catch (error) { $('formError').textContent = error.message; }
  });

  $('openFolderButton').addEventListener('click', async () => {
    try { await api('/api/open-folder', { method: 'POST', body: JSON.stringify({ path: $('outputDirectory').value }) }); }
    catch (error) { $('formError').textContent = error.message; }
  });

  $('clearLogButton').addEventListener('click', () => { logCleared = true; $('logBox').textContent = '日志显示已清空；新任务开始后会恢复。'; });

  $('backgroundFile').addEventListener('change', async (event) => {
    const file = event.target.files && event.target.files[0];
    if (!file) return;
    try {
      $('formError').classList.remove('success');
      $('formError').textContent = '';
      if (file.size > 20 * 1024 * 1024) throw new Error('背景图不能超过 20 MB。');
      const response = await fetch('/api/background', {
        method: 'POST',
        headers: { 'X-TG-Token': token, 'Content-Type': file.type || 'application/octet-stream' },
        body: file
      });
      const result = await response.json();
      if (!response.ok || result.ok === false) throw new Error(result.error || `上传失败：${response.status}`);
      applyBackground(true);
      $('formError').textContent = '背景图已保存在本机，毛玻璃效果已启用。';
      $('formError').classList.add('success');
    } catch (error) {
      $('formError').textContent = error.message;
    } finally {
      event.target.value = '';
    }
  });

  $('clearBackgroundButton').addEventListener('click', async () => {
    if (!backgroundReady || !window.confirm('确认移除本机保存的自定义背景图并恢复默认背景？')) return;
    try {
      await api('/api/background/clear', { method: 'POST', body: '{}' });
      applyBackground(false);
      $('formError').classList.remove('success');
      $('formError').textContent = '';
    } catch (error) { $('formError').textContent = error.message; }
  });

  $('shutdownButton').addEventListener('click', async () => {
    if (!window.confirm('关闭本地 WebUI 后，此页面将无法继续使用。确认关闭？')) return;
    try {
      await api('/api/shutdown', { method: 'POST', body: JSON.stringify({ force: false }) });
      document.body.innerHTML = '<main class="closed"><h1>WebUI 已关闭</h1><p>可以直接关闭此标签页。下次双击 TG下载器.cmd 会重新启动。</p></main>';
    } catch (error) { $('formError').textContent = error.message; }
  });

  async function init() {
    updateMode();
    updateScope();
    updateLoginGuide();
    try {
      const health = await api('/api/health');
      $('serverAddress').textContent = `127.0.0.1:${health.port}`;
      const result = await api('/api/config');
      applyConfig(result.config);
      await pollStatus();
    } catch (error) {
      $('formError').textContent = error.message;
    }
    window.setInterval(pollStatus, 650);
  }
  init();
})();
