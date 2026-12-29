(() => {
  'use strict';

  const state = {
    devices: [],
    activeDeviceId: null,
    activeBucket: '',
    searchQuery: '',
    photos: [],
    buckets: [],
    nextCursor: null,
    selectedHashes: new Set(),
    lightboxIndex: -1,
    lightboxZoomed: false,
    pendingConfirm: null,
    theme: localStorage.getItem('secure_ui_theme') || 'light',
  };

  const el = (id) => document.getElementById(id);

  function applyTheme(choice) {
    state.theme = choice;
    localStorage.setItem('secure_ui_theme', choice);
    if (choice === 'auto') {
      document.documentElement.removeAttribute('data-theme');
    } else {
      document.documentElement.setAttribute('data-theme', choice);
    }
    for (const btn of document.querySelectorAll('[data-theme-choice]')) {
      btn.setAttribute('aria-pressed', String(btn.dataset.themeChoice === choice));
    }
  }

  function setSidebarOpen(open) {
    el('sidebar').classList.toggle('is-open', open);
    el('sidebarBackdrop').hidden = !open;
  }

  function formatBytes(bytes) {
    const n = Number(bytes) || 0;
    if (n < 1024) return `${n} B`;
    if (n < 1048576) return `${(n / 1024).toFixed(1)} KB`;
    if (n < 1073741824) return `${(n / 1048576).toFixed(1)} MB`;
    return `${(n / 1073741824).toFixed(2)} GB`;
  }

  function formatDateTime(ms) {
    if (!ms) return 'Never';
    return new Date(ms).toLocaleString(undefined, {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
      hour: '2-digit',
      minute: '2-digit',
    });
  }

  function formatDayHeader(ms) {
    return new Date(ms || Date.now()).toLocaleDateString(undefined, {
      weekday: 'short',
      year: 'numeric',
      month: 'short',
      day: 'numeric',
    });
  }

  let toastTimer = null;
  function showToast(msg) {
    const bar = el('toastBar');
    bar.textContent = msg;
    bar.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      bar.hidden = true;
    }, 3400);
  }

  async function api(path, opts = {}) {
    const res = await fetch(path, {
      credentials: 'same-origin',
      headers: {
        ...(opts.body ? { 'Content-Type': 'application/json' } : {}),
        ...(opts.headers || {}),
      },
      ...opts,
    });
    if (res.status === 401) {
      showLogin();
      throw new Error('Unauthorized');
    }
    if (!res.ok) {
      const errBody = await res.json().catch(() => ({}));
      throw new Error(errBody.error || `Request failed (${res.status})`);
    }
    return res.json();
  }

  function showLogin() {
    setSidebarOpen(false);
    el('appView').hidden = true;
    el('loginView').hidden = false;
    el('tokenInput').focus();
  }

  function showApp() {
    el('loginView').hidden = true;
    el('appView').hidden = false;
  }

  async function loadOverview(preserveSelection = true) {
    const data = await api('/api/v1/admin/overview');
    state.devices = data.devices || [];

    el('storageUnique').textContent = formatBytes(data.unique_bytes);
    el('storageMeta').textContent =
      `${data.unique_blobs.toLocaleString()} unique photos · ${formatBytes(data.saved_bytes)} saved by dedup`;
    el('deviceCountPill').textContent = String(state.devices.length);

    const badge = el('dedupBadge');
    if (data.saved_bytes > 0) {
      badge.textContent = `Dedup saved ${formatBytes(data.saved_bytes)}`;
      badge.hidden = false;
    } else {
      badge.hidden = true;
    }

    if (state.devices.length === 0) {
      state.activeDeviceId = null;
      renderDeviceList();
      el('deviceWorkspace').hidden = true;
      el('emptyDevicesState').hidden = false;
      return;
    }

    el('emptyDevicesState').hidden = true;
    el('deviceWorkspace').hidden = false;

    const stillExists = preserveSelection && state.devices.some((d) => d.id === state.activeDeviceId);
    if (!stillExists) {
      state.activeDeviceId = state.devices[0].id;
      state.activeBucket = '';
      state.selectedHashes.clear();
    }

    renderDeviceList();
    await loadDevicePhotos(true);
  }

  function renderDeviceList() {
    const nav = el('deviceList');
    nav.replaceChildren();
    for (const dev of state.devices) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'device-item';
      btn.setAttribute('aria-current', String(dev.id === state.activeDeviceId));

      const top = document.createElement('div');
      top.className = 'device-item-top';
      const nameSpan = document.createElement('span');
      nameSpan.className = 'device-item-name';
      nameSpan.textContent = dev.name;
      const countSpan = document.createElement('span');
      countSpan.className = 'device-item-count';
      countSpan.textContent = dev.photo_count.toLocaleString();
      top.append(nameSpan, countSpan);

      const sub = document.createElement('div');
      sub.className = 'device-item-sub';
      sub.textContent = `${dev.model || 'Android'} · ${formatBytes(dev.total_bytes)}`;

      btn.append(top, sub);
      btn.addEventListener('click', async () => {
        setSidebarOpen(false);
        if (state.activeDeviceId === dev.id) return;
        state.activeDeviceId = dev.id;
        state.activeBucket = '';
        state.searchQuery = '';
        el('searchInput').value = '';
        state.selectedHashes.clear();
        renderDeviceList();
        await loadDevicePhotos(true);
      });
      nav.append(btn);
    }
  }

  async function loadDevicePhotos(reset) {
    if (!state.activeDeviceId) return;
    const params = new URLSearchParams({ limit: '120' });
    if (state.activeBucket) params.set('bucket', state.activeBucket);
    if (state.searchQuery) params.set('q', state.searchQuery);
    if (!reset && state.nextCursor) params.set('cursor', state.nextCursor);

    const page = await api(`/api/v1/admin/devices/${encodeURIComponent(state.activeDeviceId)}/photos?${params}`);
    const dev = page.device;

    el('activeDeviceName').textContent = dev.name;
    el('activeDeviceMeta').textContent =
      `${dev.model || 'Android'} (Android ${dev.android_version || '?'}) · ${dev.photo_count.toLocaleString()} photos · ${formatBytes(dev.total_bytes)} · Last backup ${formatDateTime(dev.last_sync_at)}`;
    el('downloadAllBtn').disabled = dev.photo_count === 0;

    state.buckets = page.buckets || [];
    renderBucketChips(dev.photo_count);

    if (reset) {
      state.photos = page.photos || [];
    } else {
      state.photos = state.photos.concat(page.photos || []);
    }
    state.nextCursor = page.next_cursor || null;
    el('loadMoreBtn').hidden = !state.nextCursor;

    renderPhotos();
    updateSelectionBar();
  }

  function renderBucketChips(totalDeviceCount) {
    const row = el('bucketChips');
    row.replaceChildren();

    const makeChip = (label, value, count) => {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.role = 'tab';
      btn.className = 'chip';
      btn.setAttribute('aria-selected', String(state.activeBucket === value));
      btn.textContent = `${label} (${count.toLocaleString()})`;
      btn.addEventListener('click', async () => {
        state.activeBucket = value;
        state.selectedHashes.clear();
        await loadDevicePhotos(true);
      });
      return btn;
    };

    row.append(makeChip('All', '', totalDeviceCount));
    for (const b of state.buckets) {
      row.append(makeChip(b.bucket_name, b.bucket_name, b.count));
    }
  }

  function renderPhotos() {
    const container = el('photosContainer');
    container.replaceChildren();

    if (state.photos.length === 0) {
      el('emptyPhotosState').hidden = false;
      return;
    }
    el('emptyPhotosState').hidden = true;

    const groups = new Map();
    state.photos.forEach((p, idx) => {
      const key = formatDayHeader(p.taken_at);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push({ photo: p, idx });
    });

    for (const [dayLabel, entries] of groups) {
      const section = document.createElement('section');
      section.className = 'date-group';

      const headerRow = document.createElement('div');
      headerRow.className = 'date-group-header';

      const heading = document.createElement('h2');
      heading.className = 'date-heading';
      heading.textContent = dayLabel;

      const dayHashes = entries.map((e) => e.photo.sha256);
      const allDaySelected = dayHashes.every((h) => state.selectedHashes.has(h));
      const dayBtn = document.createElement('button');
      dayBtn.type = 'button';
      dayBtn.className = 'date-select-btn';
      dayBtn.textContent = allDaySelected ? 'Deselect day' : 'Select day';
      dayBtn.addEventListener('click', () => {
        if (allDaySelected) {
          for (const h of dayHashes) state.selectedHashes.delete(h);
        } else {
          for (const h of dayHashes) state.selectedHashes.add(h);
        }
        renderPhotos();
        updateSelectionBar();
      });

      headerRow.append(heading, dayBtn);

      const grid = document.createElement('div');
      grid.className = 'photo-grid';

      for (const { photo, idx } of entries) {
        const isSelected = state.selectedHashes.has(photo.sha256);
        const card = document.createElement('article');
        card.className = 'photo-card';
        card.dataset.hash = photo.sha256;
        card.dataset.selected = String(isSelected);

        const openBtn = document.createElement('button');
        openBtn.type = 'button';
        openBtn.className = 'photo-open-btn';
        openBtn.setAttribute('aria-label', `Preview ${photo.file_name}`);
        openBtn.addEventListener('click', () => openLightbox(idx));

        const img = document.createElement('img');
        img.className = 'photo-thumb';
        img.loading = 'lazy';
        img.decoding = 'async';
        img.alt = photo.file_name;
        img.src = `/api/v1/media/thumb/${photo.sha256}`;
        openBtn.append(img);

        const checkBtn = document.createElement('button');
        checkBtn.type = 'button';
        checkBtn.className = 'photo-select-toggle';
        checkBtn.setAttribute('aria-label', `Select ${photo.file_name}`);
        checkBtn.setAttribute('aria-pressed', String(isSelected));
        checkBtn.textContent = isSelected ? '✓' : '';
        checkBtn.addEventListener('click', (e) => {
          e.stopPropagation();
          toggleSelectHash(photo.sha256);
        });

        const caption = document.createElement('div');
        caption.className = 'photo-caption';
        const folderSpan = document.createElement('span');
        folderSpan.textContent = photo.bucket_name;
        const sizeSpan = document.createElement('span');
        sizeSpan.textContent = formatBytes(photo.size_bytes);
        caption.append(folderSpan, sizeSpan);

        card.append(openBtn, checkBtn, caption);
        grid.append(card);
      }

      section.append(headerRow, grid);
      container.append(section);
    }
  }

  function areAllLoadedSelected() {
    return state.photos.length > 0 && state.photos.every((p) => state.selectedHashes.has(p.sha256));
  }

  function toggleSelectAllLoaded() {
    if (state.photos.length === 0) return;
    if (areAllLoadedSelected()) {
      state.selectedHashes.clear();
    } else {
      for (const p of state.photos) state.selectedHashes.add(p.sha256);
    }
    renderPhotos();
    updateSelectionBar();
  }

  function toggleSelectHash(hash) {
    if (state.selectedHashes.has(hash)) {
      state.selectedHashes.delete(hash);
    } else {
      state.selectedHashes.add(hash);
    }
    renderPhotos();
    updateSelectionBar();
  }

  function updateSelectionBar() {
    const count = state.selectedHashes.size;
    const allSel = areAllLoadedSelected();
    const toolbarBtn = el('toolbarSelectAllBtn');
    toolbarBtn.disabled = state.photos.length === 0;
    toolbarBtn.textContent = allSel ? 'Deselect all' : 'Select all';

    const bar = el('selectionBar');
    bar.hidden = count === 0;
    el('selectionCount').textContent = `${count.toLocaleString()} selected`;
    el('selectAllBtn').textContent = allSel ? 'Deselect all' : 'Select all';
  }

  function setLightboxZoom(zoomed) {
    state.lightboxZoomed = zoomed;
    const stage = el('lightboxStage');
    const btn = el('lightboxZoomBtn');
    stage.classList.toggle('is-zoomed', zoomed);
    btn.setAttribute('aria-pressed', String(zoomed));
    btn.textContent = zoomed ? 'Fit' : 'Zoom';
    el('lightboxViewport').scrollTop = 0;
    el('lightboxViewport').scrollLeft = 0;
  }

  function openLightbox(index) {
    if (index < 0 || index >= state.photos.length) return;
    state.lightboxIndex = index;
    setLightboxZoom(false);
    const p = state.photos[index];

    el('lightboxTitle').textContent = p.file_name;
    const dims = p.width && p.height ? ` · ${p.width}×${p.height}` : '';
    el('lightboxSub').textContent =
      `${p.bucket_name} · ${formatBytes(p.size_bytes)}${dims} · ${formatDateTime(p.taken_at)}`;
    el('lightboxImg').src = `/api/v1/media/original/${p.sha256}`;
    el('lightboxImg').alt = p.file_name;

    const dl = el('lightboxDownloadLink');
    dl.href = `/api/v1/media/original/${p.sha256}?download=1&name=${encodeURIComponent(p.file_name)}`;
    dl.setAttribute('download', p.file_name);

    el('lightboxFooter').textContent = `SHA-256: ${p.sha256} · Path: ${p.relative_path || p.bucket_name}`;
    el('lightboxPrevBtn').disabled = index === 0;
    el('lightboxNextBtn').disabled = index === state.photos.length - 1;

    const dlg = el('lightboxDialog');
    if (!dlg.open) dlg.showModal();
  }

  function askConfirm({ title, message, showReuploadToggle, onConfirm }) {
    el('confirmTitle').textContent = title;
    el('confirmMessage').textContent = message;
    el('allowReuploadRow').hidden = !showReuploadToggle;
    el('allowReuploadInput').checked = false;
    state.pendingConfirm = onConfirm;
    const dlg = el('confirmDialog');
    dlg.returnValue = '';
    dlg.showModal();
  }

  async function downloadZip(hashes) {
    if (!state.activeDeviceId) return;
    showToast('Preparing .zip archive…');
    const res = await fetch(`/api/v1/admin/devices/${encodeURIComponent(state.activeDeviceId)}/download-zip`, {
      method: 'POST',
      credentials: 'same-origin',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        sha256s: hashes || null,
        bucket: hashes ? null : (state.activeBucket || null),
      }),
    });
    if (!res.ok) {
      showToast('Failed to build archive');
      return;
    }
    const blob = await res.blob();
    const disposition = res.headers.get('content-disposition') || '';
    const match = disposition.match(/filename="([^"]+)"/);
    const filename = match ? match[1] : 'secure-backup.zip';

    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  }

  function setupDialogLightDismissFallback() {
    if (!('closedBy' in HTMLDialogElement.prototype)) {
      for (const dialog of document.querySelectorAll('dialog[closedby="any"]')) {
        dialog.addEventListener('click', (event) => {
          if (event.target !== dialog) return;
          const rect = dialog.getBoundingClientRect();
          const inside =
            rect.top <= event.clientY &&
            event.clientY <= rect.top + rect.height &&
            rect.left <= event.clientX &&
            event.clientX <= rect.left + rect.width;
          if (!inside) dialog.close();
        });
      }
    }
  }

  function setupLightboxSwipe() {
    const stage = el('lightboxStage');
    let startX = 0;
    let startY = 0;
    stage.addEventListener('touchstart', (e) => {
      if (state.lightboxZoomed || e.touches.length !== 1) return;
      startX = e.touches[0].clientX;
      startY = e.touches[0].clientY;
    }, { passive: true });
    stage.addEventListener('touchend', (e) => {
      if (state.lightboxZoomed || e.changedTouches.length !== 1) return;
      const dx = e.changedTouches[0].clientX - startX;
      const dy = e.changedTouches[0].clientY - startY;
      if (Math.abs(dx) < 56 || Math.abs(dx) < Math.abs(dy) * 1.4) return;
      if (dx < 0 && state.lightboxIndex < state.photos.length - 1) {
        openLightbox(state.lightboxIndex + 1);
      } else if (dx > 0 && state.lightboxIndex > 0) {
        openLightbox(state.lightboxIndex - 1);
      }
    }, { passive: true });
  }

  function bindEvents() {
    applyTheme(state.theme);
    setupDialogLightDismissFallback();
    setupLightboxSwipe();

    for (const btn of document.querySelectorAll('[data-theme-choice]')) {
      btn.addEventListener('click', () => applyTheme(btn.dataset.themeChoice));
    }

    el('toggleTokenBtn').addEventListener('click', () => {
      const inp = el('tokenInput');
      const showing = inp.type === 'text';
      inp.type = showing ? 'password' : 'text';
      el('toggleTokenBtn').textContent = showing ? 'Show' : 'Hide';
    });

    el('loginForm').addEventListener('submit', async (e) => {
      e.preventDefault();
      el('loginError').textContent = '';
      const token = el('tokenInput').value.trim();
      if (!token) {
        el('loginError').textContent = 'Enter your server access token.';
        return;
      }
      el('loginSubmitBtn').disabled = true;
      try {
        await api('/api/v1/auth/login', {
          method: 'POST',
          body: JSON.stringify({ token }),
        });
        el('tokenInput').value = '';
        showApp();
        await loadOverview(false);
      } catch (err) {
        el('loginError').textContent = err.message || 'Invalid access token.';
      } finally {
        el('loginSubmitBtn').disabled = false;
      }
    });

    el('logoutBtn').addEventListener('click', async () => {
      await fetch('/api/v1/auth/logout', { method: 'POST', credentials: 'same-origin' });
      showLogin();
    });

    el('refreshBtn').addEventListener('click', () => loadOverview(true));
    el('mobileMenuBtn').addEventListener('click', () => {
      setSidebarOpen(!el('sidebar').classList.contains('is-open'));
    });
    el('closeSidebarBtn').addEventListener('click', () => setSidebarOpen(false));
    el('sidebarBackdrop').addEventListener('click', () => setSidebarOpen(false));

    let searchDebounce = null;
    el('searchInput').addEventListener('input', (e) => {
      clearTimeout(searchDebounce);
      searchDebounce = setTimeout(async () => {
        state.searchQuery = e.target.value.trim();
        await loadDevicePhotos(true);
      }, 240);
    });

    el('loadMoreBtn').addEventListener('click', () => loadDevicePhotos(false));

    el('toolbarSelectAllBtn').addEventListener('click', toggleSelectAllLoaded);
    el('selectAllBtn').addEventListener('click', toggleSelectAllLoaded);

    el('clearSelectionBtn').addEventListener('click', () => {
      state.selectedHashes.clear();
      renderPhotos();
      updateSelectionBar();
    });

    el('downloadAllBtn').addEventListener('click', () => downloadZip(null));
    el('downloadSelectedBtn').addEventListener('click', () => {
      if (state.selectedHashes.size > 0) downloadZip(Array.from(state.selectedHashes));
    });

    el('deleteSelectedBtn').addEventListener('click', () => {
      const hashes = Array.from(state.selectedHashes);
      if (hashes.length === 0) return;
      askConfirm({
        title: `Delete ${hashes.length.toLocaleString()} photo${hashes.length === 1 ? '' : 's'}?`,
        message: 'Selected photos will be removed from this mobile backup and unreferenced files will be deleted from server disk.',
        showReuploadToggle: true,
        onConfirm: async (allowReupload) => {
          await api(`/api/v1/admin/devices/${encodeURIComponent(state.activeDeviceId)}/delete-photos`, {
            method: 'POST',
            body: JSON.stringify({ sha256s: hashes, allow_reupload: allowReupload }),
          });
          state.selectedHashes.clear();
          showToast('Photos deleted');
          await loadOverview(true);
        },
      });
    });

    el('deleteDeviceBtn').addEventListener('click', () => {
      const dev = state.devices.find((d) => d.id === state.activeDeviceId);
      if (!dev) return;
      askConfirm({
        title: `Delete ${dev.name}?`,
        message: `All ${dev.photo_count.toLocaleString()} backed-up photo mappings for ${dev.name} and any unshared files on disk will be permanently deleted.`,
        showReuploadToggle: false,
        onConfirm: async () => {
          await api(`/api/v1/admin/devices/${encodeURIComponent(dev.id)}`, { method: 'DELETE' });
          showToast(`Deleted ${dev.name}`);
          await loadOverview(false);
        },
      });
    });

    el('confirmDialog').addEventListener('close', async () => {
      const dlg = el('confirmDialog');
      const choice = dlg.returnValue;
      dlg.returnValue = '';
      const fn = state.pendingConfirm;
      state.pendingConfirm = null;
      if (choice === 'confirm' && fn) {
        try {
          await fn(el('allowReuploadInput').checked);
        } catch (err) {
          showToast(err.message || 'Delete failed');
        }
      }
    });

    el('renameDeviceBtn').addEventListener('click', () => {
      const dev = state.devices.find((d) => d.id === state.activeDeviceId);
      if (!dev) return;
      el('renameInput').value = dev.name;
      const dlg = el('renameDialog');
      dlg.returnValue = '';
      dlg.showModal();
      el('renameInput').select();
    });

    el('renameDialog').addEventListener('close', async () => {
      const dlg = el('renameDialog');
      const action = dlg.returnValue;
      dlg.returnValue = '';
      if (action !== 'save' || !state.activeDeviceId) return;
      const name = el('renameInput').value.trim();
      if (!name) return;
      try {
        await api(`/api/v1/admin/devices/${encodeURIComponent(state.activeDeviceId)}`, {
          method: 'PATCH',
          body: JSON.stringify({ name }),
        });
        showToast('Mobile renamed');
        await loadOverview(true);
      } catch (err) {
        showToast(err.message || 'Rename failed');
      }
    });

    el('lightboxZoomBtn').addEventListener('click', () => setLightboxZoom(!state.lightboxZoomed));
    el('lightboxImg').addEventListener('click', () => setLightboxZoom(!state.lightboxZoomed));
    el('lightboxPrevBtn').addEventListener('click', () => openLightbox(state.lightboxIndex - 1));
    el('lightboxNextBtn').addEventListener('click', () => openLightbox(state.lightboxIndex + 1));

    el('lightboxDeleteBtn').addEventListener('click', () => {
      const p = state.photos[state.lightboxIndex];
      if (!p) return;
      el('lightboxDialog').close();
      askConfirm({
        title: `Delete ${p.file_name}?`,
        message: 'This photo will be removed from this mobile backup on the server.',
        showReuploadToggle: true,
        onConfirm: async (allowReupload) => {
          await api(`/api/v1/admin/devices/${encodeURIComponent(state.activeDeviceId)}/delete-photos`, {
            method: 'POST',
            body: JSON.stringify({ sha256s: [p.sha256], allow_reupload: allowReupload }),
          });
          state.selectedHashes.delete(p.sha256);
          showToast('Photo deleted');
          await loadOverview(true);
        },
      });
    });

    document.addEventListener('keydown', (e) => {
      if (!el('lightboxDialog').open) return;
      if (e.key === 'ArrowLeft' && state.lightboxIndex > 0) {
        openLightbox(state.lightboxIndex - 1);
      } else if (e.key === 'ArrowRight' && state.lightboxIndex < state.photos.length - 1) {
        openLightbox(state.lightboxIndex + 1);
      }
    });
  }

  async function init() {
    bindEvents();
    try {
      const s = await fetch('/api/v1/auth/session', { credentials: 'same-origin' }).then((r) => r.json());
      if (s.authenticated) {
        showApp();
        await loadOverview(false);
      } else {
        showLogin();
      }
    } catch {
      showLogin();
    }
  }

  init();
})();
