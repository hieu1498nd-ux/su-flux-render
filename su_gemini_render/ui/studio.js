(function () {
  'use strict';

  var MIN_CROP_PX = 256;

  var state = {
    config: null,
    model: null,
    capture: null,
    history: [],
    selectedEntryId: null,
    viewMode: 'viewport', // viewport | result | compare
    compareSwapped: false,
    rendering: false,
    renderTimer: null,
    renderStartedAt: 0,
    intervention: 'strict',
    crop: {
      active: false,
      x: 0,
      y: 0,
      w: 0,
      h: 0,
      imgDisplayW: 0,
      imgDisplayH: 0
    }
  };

  function el(id) {
    return document.getElementById(id);
  }

  function callRuby(name, arg) {
    if (window.sketchup && typeof window.sketchup[name] === 'function') {
      if (arg === undefined) {
        window.sketchup[name]();
      } else {
        window.sketchup[name](arg);
      }
      return true;
    }
    showAlert('Không kết nối được với SketchUp. Hãy đóng và mở lại cửa sổ Studio.', 'error');
    return false;
  }

  function showAlert(message, type, showKeyBtn) {
    var banner = el('alert-banner');
    banner.classList.remove('hidden', 'is-info', 'is-warn');
    if (type === 'info') banner.classList.add('is-info');
    if (type === 'warn') banner.classList.add('is-warn');
    el('alert-text').textContent = message;
    el('btn-alert-settings').classList.toggle('hidden', !showKeyBtn);
  }

  function hideAlert() {
    el('alert-banner').classList.add('hidden');
  }

  function selectedEntry() {
    if (!state.selectedEntryId) return null;
    for (var i = 0; i < state.history.length; i++) {
      if (state.history[i].id === state.selectedEntryId) return state.history[i];
    }
    return null;
  }

  function parseRatio(value) {
    if (!value || value === 'original') return null;
    var parts = value.split(':');
    if (parts.length !== 2) return null;
    var a = Number(parts[0]);
    var b = Number(parts[1]);
    return a > 0 && b > 0 ? a / b : null;
  }

  /* ---- Mode & Stage Rendering ---- */

  function setViewMode(mode) {
    var entry = selectedEntry();
    if ((mode === 'result' || mode === 'compare') && !entry) {
      mode = 'viewport';
    }
    state.viewMode = mode;

    ['viewport', 'result', 'compare'].forEach(function (m) {
      var tab = el('tab-' + m);
      tab.setAttribute('aria-selected', String(m === mode));
    });

    el('tab-result').disabled = !entry;
    el('tab-compare').disabled = !(entry && entry.source_url && entry.result_url);

    el('viewport-wrap').classList.toggle('hidden', mode !== 'viewport' || !state.capture);
    el('result-wrap').classList.toggle('hidden', mode !== 'result' || !entry);
    el('compare-wrap').classList.toggle('hidden', mode !== 'compare' || !entry);
    el('empty-stage').classList.toggle('hidden', !(mode === 'viewport' && !state.capture));

    var showingEntry = (mode === 'result' || mode === 'compare') && Boolean(entry);
    el('result-actions').classList.toggle('hidden', !showingEntry);
    el('btn-swap-compare').classList.toggle('hidden', mode !== 'compare');
    el('btn-center-compare').classList.toggle('hidden', mode !== 'compare');

    if (mode === 'viewport') {
      if (state.capture) {
        el('stage-meta').textContent = 'Viewport gốc · ' + state.capture.width + ' × ' + state.capture.height + ' px';
      } else {
        el('stage-meta').textContent = 'Chưa có ảnh viewport';
      }
      requestAnimationFrame(updateCropLayout);
    } else if (entry) {
      var dims = entry.width && entry.height ? entry.width + ' × ' + entry.height + ' px' : 'Ảnh render';
      var dur = entry.duration_sec ? ' · ' + entry.duration_sec + 's' : '';
      el('stage-meta').textContent = dims + dur + ' · ' + entry.model + ' (' + entry.resolution + ')';

      el('result-img').src = entry.result_url;
      updateCompareImages(entry);
    }
  }

  function updateCompareImages(entry) {
    if (!entry) return;
    var leftUrl = state.compareSwapped ? entry.result_url : entry.source_url;
    var rightUrl = state.compareSwapped ? entry.source_url : entry.result_url;
    el('compare-left-img').src = leftUrl || '';
    el('compare-right-img').src = rightUrl || '';
    el('compare-label-left').textContent = state.compareSwapped ? 'Ảnh Render AI' : 'Ảnh gốc SketchUp';
    el('compare-label-right').textContent = state.compareSwapped ? 'Ảnh gốc SketchUp' : 'Ảnh Render AI';
  }

  function setCompareSplit(percent) {
    var clamped = Math.max(0, Math.min(100, Number(percent)));
    el('compare-range').value = String(clamped);
    el('compare-left-clip').style.clipPath = 'inset(0 ' + (100 - clamped) + '% 0 0)';
    el('compare-divider').style.left = clamped + '%';
  }

  /* ---- Aspect Ratio Crop Box ---- */

  function updateCropLayout() {
    var overlay = el('crop-overlay');
    var img = el('viewport-img');
    var ratio = parseRatio(el('opt-aspect').value);

    if (!state.capture || !ratio || state.viewMode !== 'viewport') {
      state.crop.active = false;
      overlay.classList.add('hidden');
      return;
    }

    var dispW = img.clientWidth;
    var dispH = img.clientHeight;
    if (dispW < 20 || dispH < 20) return;

    var boxW = dispW;
    var boxH = dispW / ratio;
    if (boxH > dispH) {
      boxH = dispH;
      boxW = dispH * ratio;
    }

    state.crop.active = true;
    state.crop.imgDisplayW = dispW;
    state.crop.imgDisplayH = dispH;
    state.crop.w = boxW;
    state.crop.h = boxH;
    state.crop.x = Math.max(0, Math.min(dispW - boxW, (dispW - boxW) / 2));
    state.crop.y = Math.max(0, Math.min(dispH - boxH, (dispH - boxH) / 2));

    overlay.classList.remove('hidden');
    applyCropBoxStyle();
  }

  function applyCropBoxStyle() {
    var box = el('crop-box');
    box.style.left = state.crop.x + 'px';
    box.style.top = state.crop.y + 'px';
    box.style.width = state.crop.w + 'px';
    box.style.height = state.crop.h + 'px';

    if (state.capture && state.crop.imgDisplayW > 0) {
      var scaleX = state.capture.width / state.crop.imgDisplayW;
      var scaleY = state.capture.height / state.crop.imgDisplayH;
      var pxW = Math.round(state.crop.w * scaleX);
      var pxH = Math.round(state.crop.h * scaleY);
      el('crop-label').textContent = el('opt-aspect').value + ' · ' + pxW + '×' + pxH + 'px';
    }
  }

  function bindCropDrag() {
    var box = el('crop-box');
    var dragging = false;
    var startClientX = 0;
    var startClientY = 0;
    var startX = 0;
    var startY = 0;

    box.addEventListener('pointerdown', function (e) {
      if (!state.crop.active) return;
      dragging = true;
      startClientX = e.clientX;
      startClientY = e.clientY;
      startX = state.crop.x;
      startY = state.crop.y;
      box.setPointerCapture(e.pointerId);
    });

    box.addEventListener('pointermove', function (e) {
      if (!dragging) return;
      var dx = e.clientX - startClientX;
      var dy = e.clientY - startClientY;
      state.crop.x = Math.max(0, Math.min(state.crop.imgDisplayW - state.crop.w, startX + dx));
      state.crop.y = Math.max(0, Math.min(state.crop.imgDisplayH - state.crop.h, startY + dy));
      applyCropBoxStyle();
    });

    function stopDrag() {
      dragging = false;
    }

    box.addEventListener('pointerup', stopDrag);
    box.addEventListener('pointercancel', stopDrag);
  }

  function prepareSourceDataUrl() {
    if (!state.capture || !state.capture.data_url) {
      throw new Error('Chưa có ảnh viewport. Hãy nhấn "Chụp lại Viewport" trước.');
    }

    var ratio = parseRatio(el('opt-aspect').value);
    if (!ratio || !state.crop.active) {
      return state.capture.data_url;
    }

    var img = el('viewport-img');
    var scaleX = state.capture.width / state.crop.imgDisplayW;
    var scaleY = state.capture.height / state.crop.imgDisplayH;
    var sx = Math.max(0, Math.round(state.crop.x * scaleX));
    var sy = Math.max(0, Math.round(state.crop.y * scaleY));
    var sw = Math.min(state.capture.width - sx, Math.round(state.crop.w * scaleX));
    var sh = Math.min(state.capture.height - sy, Math.round(state.crop.h * scaleY));

    if (sw < MIN_CROP_PX || sh < MIN_CROP_PX) {
      throw new Error('Vùng ảnh sau khi cắt chỉ còn ' + sw + '×' + sh + 'px (tối thiểu ' + MIN_CROP_PX + '×' + MIN_CROP_PX + 'px).');
    }

    var canvas = document.createElement('canvas');
    canvas.width = sw;
    canvas.height = sh;
    var ctx = canvas.getContext('2d');
    ctx.drawImage(img, sx, sy, sw, sh, 0, 0, sw, sh);
    return canvas.toDataURL('image/png');
  }

  /* ---- Form State & Settings ---- */

  function collectRenderSettings() {
    var preserve = [];
    document.querySelectorAll('[data-preserve]:checked').forEach(function (cb) {
      preserve.push(cb.getAttribute('data-preserve'));
    });

    var restrict = [];
    document.querySelectorAll('[data-restrict]:checked').forEach(function (cb) {
      restrict.push(cb.getAttribute('data-restrict'));
    });

    return {
      space: el('opt-space').value,
      intervention: state.intervention,
      interior_style: el('opt-interior-style').value,
      photo_style: el('opt-photo-style').value,
      lighting: el('opt-lighting').value,
      lens: el('opt-lens').value,
      enhance_pbr: el('opt-pbr').checked,
      preserve: preserve,
      restrict: restrict,
      additions: {
        ceiling: el('add-ceiling').value,
        floor: el('add-floor').value,
        walls: el('add-walls').value,
        curtains: el('add-curtains').value,
        decor: el('add-decor').value
      },
      exterior: {
        view_type: el('ext-view').value,
        context: el('ext-context').value,
        lighting: el('ext-lighting').value,
        landscaping: el('ext-landscaping').value,
        activity: el('ext-activity').value
      },
      custom_prompt: el('opt-prompt').value.trim()
    };
  }

  function applyRenderSettings(s) {
    if (!s || typeof s !== 'object') return;
    if (s.space) el('opt-space').value = s.space;
    setIntervention(s.intervention || 'strict');
    toggleSpaceSection();

    if (s.interior_style) el('opt-interior-style').value = s.interior_style;
    if (s.photo_style) el('opt-photo-style').value = s.photo_style;
    if (s.lighting) el('opt-lighting').value = s.lighting;
    if (s.lens) el('opt-lens').value = s.lens;
    el('opt-pbr').checked = s.enhance_pbr !== false;

    var additions = s.additions || {};
    el('add-ceiling').value = additions.ceiling || '';
    el('add-floor').value = additions.floor || '';
    el('add-walls').value = additions.walls || '';
    el('add-curtains').value = additions.curtains || '';
    el('add-decor').value = additions.decor || '';

    var ext = s.exterior || {};
    if (ext.view_type) el('ext-view').value = ext.view_type;
    if (ext.context) el('ext-context').value = ext.context;
    if (ext.lighting) el('ext-lighting').value = ext.lighting;
    if (ext.landscaping) el('ext-landscaping').value = ext.landscaping;
    if (ext.activity) el('ext-activity').value = ext.activity;

    var preserveSet = Array.isArray(s.preserve) ? s.preserve : [];
    document.querySelectorAll('[data-preserve]').forEach(function (cb) {
      cb.checked = preserveSet.indexOf(cb.getAttribute('data-preserve')) !== -1;
    });

    var restrictSet = Array.isArray(s.restrict) ? s.restrict : [];
    document.querySelectorAll('[data-restrict]').forEach(function (cb) {
      cb.checked = restrictSet.indexOf(cb.getAttribute('data-restrict')) !== -1;
    });

    el('opt-prompt').value = s.custom_prompt || '';
    updatePromptCount();
  }

  function resetDefaults() {
    el('opt-space').value = 'auto';
    setIntervention('strict');
    toggleSpaceSection();
    el('opt-interior-style').value = 'auto';
    el('opt-photo-style').value = 'auto';
    el('opt-lighting').value = 'auto';
    el('opt-lens').value = 'auto';
    el('opt-pbr').checked = true;
    ['add-ceiling', 'add-floor', 'add-walls', 'add-curtains', 'add-decor'].forEach(function (id) {
      el(id).value = '';
    });
    el('ext-view').value = 'current';
    el('ext-context').value = 'vietnamese_townhouse';
    el('ext-lighting').value = 'warm_late_afternoon';
    el('ext-landscaping').value = 'subtle';
    el('ext-activity').value = 'none';
    document.querySelectorAll('[data-preserve]').forEach(function (cb) { cb.checked = true; });
    document.querySelectorAll('[data-restrict]').forEach(function (cb) { cb.checked = false; });
    el('opt-prompt').value = '';
    el('opt-aspect').value = 'original';
    updatePromptCount();
    updateCropLayout();
  }

  function setIntervention(value) {
    state.intervention = value;
    document.querySelectorAll('.seg-btn').forEach(function (btn) {
      var active = btn.getAttribute('data-intervention') === value;
      btn.classList.toggle('active', active);
      btn.setAttribute('aria-pressed', String(active));
    });
  }

  function toggleSpaceSection() {
    var isExterior = el('opt-space').value === 'exterior';
    el('section-interior').classList.toggle('hidden', isExterior);
    el('section-exterior').classList.toggle('hidden', !isExterior);
  }

  function updatePromptCount() {
    el('prompt-count').textContent = el('opt-prompt').value.length + ' / 2000';
  }

  function populateConfigUI(cfg) {
    state.config = cfg;
    var models = cfg.available_models || [];

    ['opt-model', 'cfg-model'].forEach(function (selectId) {
      var sel = el(selectId);
      sel.innerHTML = '';
      models.forEach(function (m) {
        var opt = document.createElement('option');
        opt.value = m.id;
        opt.textContent = m.label;
        sel.appendChild(opt);
      });
      if (cfg.custom_model) {
        var customOpt = document.createElement('option');
        customOpt.value = cfg.custom_model;
        customOpt.textContent = cfg.custom_model + ' (Tùy chỉnh)';
        sel.appendChild(customOpt);
      }
    });

    el('opt-model').value = cfg.effective_model || cfg.model;
    el('opt-resolution').value = cfg.resolution || '1K';

    el('cfg-model').value = cfg.model || (models[0] && models[0].id) || '';
    el('cfg-custom-model').value = cfg.custom_model || '';
    el('cfg-resolution').value = cfg.resolution || '1K';
    el('cfg-capture-edge').value = String(cfg.capture_max_edge || 1400);

    var settingsBtn = el('btn-settings');
    settingsBtn.classList.toggle('btn-warn', !cfg.has_api_key);
    el('settings-label').textContent = cfg.has_api_key ? 'Cài đặt API' : 'Chưa có API Key';
    el('cfg-key-status').textContent = cfg.has_api_key
      ? 'Đã lưu key (' + cfg.api_key_masked + '). Để trống ô này nếu muốn giữ nguyên key cũ.'
      : 'Chưa có API Key. Key được lưu cục bộ trong AppData, không lưu vào file .skp.';
  }

  /* ---- History Filmstrip ---- */

  function renderHistoryList() {
    var list = el('history-list');
    el('history-count').textContent = state.history.length + ' ảnh';
    list.innerHTML = '';

    if (state.history.length === 0) {
      var empty = document.createElement('div');
      empty.className = 'history-empty';
      empty.textContent = 'Chưa có ảnh render nào cho file SketchUp này.';
      list.appendChild(empty);
      return;
    }

    state.history.forEach(function (entry) {
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'history-item' + (entry.id === state.selectedEntryId ? ' active' : '');
      btn.title = 'Mở ảnh render (' + entry.model + ' · ' + entry.resolution + ')';

      var img = document.createElement('img');
      img.src = entry.result_url || '';
      img.alt = 'Ảnh lịch sử ' + entry.id;
      btn.appendChild(img);

      var badge = document.createElement('span');
      badge.className = 'history-item-meta';
      badge.textContent = entry.resolution + (entry.duration_sec ? ' · ' + entry.duration_sec + 's' : '');
      btn.appendChild(badge);

      btn.addEventListener('click', function () {
        state.selectedEntryId = entry.id;
        renderHistoryList();
        setViewMode(state.viewMode === 'compare' ? 'compare' : 'result');
      });

      list.appendChild(btn);
    });
  }

  /* ---- Rendering Lifecycle ---- */

  function setRendering(active, info) {
    state.rendering = active;
    el('render-overlay').classList.toggle('hidden', !active);
    el('btn-render').disabled = active;
    el('btn-capture').disabled = active;

    if (state.renderTimer) {
      clearInterval(state.renderTimer);
      state.renderTimer = null;
    }

    if (active) {
      state.renderStartedAt = Date.now();
      var modelLabel = (info && info.model) || el('opt-model').value;
      el('render-status-title').textContent = 'Đang render bằng ' + modelLabel + '…';
      el('render-status-sub').textContent = '0.0s · SketchUp vẫn thao tác bình thường';
      state.renderTimer = setInterval(function () {
        var elapsed = ((Date.now() - state.renderStartedAt) / 1000).toFixed(1);
        el('render-status-sub').textContent = elapsed + 's · Đang chờ ảnh từ Google Gemini';
      }, 200);
    }
  }

  function startRender() {
    hideAlert();
    if (!state.config || !state.config.has_api_key) {
      showAlert('Chưa cấu hình Google Gemini API Key. Hãy nhập API Key trước khi render.', 'warn', true);
      openSettingsModal();
      return;
    }

    var sourceDataUrl;
    try {
      sourceDataUrl = prepareSourceDataUrl();
    } catch (err) {
      showAlert(err.message, 'error');
      return;
    }

    var payload = {
      image_data_url: sourceDataUrl,
      model: el('opt-model').value,
      resolution: el('opt-resolution').value,
      aspect_ratio: el('opt-aspect').value,
      settings: collectRenderSettings()
    };

    callRuby('start_render', JSON.stringify(payload));
  }

  /* ---- Settings Modal ---- */

  function openSettingsModal() {
    el('cfg-api-key').value = '';
    el('cfg-api-key').type = 'password';
    el('btn-toggle-key').textContent = 'Hiện';
    el('settings-dialog').showModal();
  }

  function closeSettingsModal() {
    el('settings-dialog').close();
  }

  /* ---- Ruby -> JS Event Dispatcher ---- */

  window.SUGR = {
    dispatch: function (event, payload) {
      if (event === 'init') {
        if (payload.config) populateConfigUI(payload.config);
        if (payload.model) {
          state.model = payload.model;
          var savedTag = payload.model.saved ? '' : ' (chưa lưu)';
          el('model-title').textContent = payload.model.title + savedTag;
        }
        state.history = Array.isArray(payload.history) ? payload.history : [];
        if (state.history.length > 0) {
          state.selectedEntryId = state.history[0].id;
        }
        renderHistoryList();
        setViewMode('viewport');
        if (payload.config && !payload.config.has_api_key) {
          showAlert('Nhập Google Gemini API Key trong Cài đặt để bắt đầu render.', 'warn', true);
        }
      } else if (event === 'viewport_captured') {
        if (!payload.ok) {
          showAlert(payload.error || 'Không chụp được viewport từ SketchUp.', 'error');
          return;
        }
        state.capture = payload.capture;
        if (payload.capture.model_title) {
          var unsaved = payload.capture.model_path ? '' : ' (chưa lưu)';
          el('model-title').textContent = payload.capture.model_title + unsaved;
        }
        var img = el('viewport-img');
        img.onload = function () {
          setViewMode('viewport');
        };
        img.src = payload.capture.data_url;
      } else if (event === 'settings_saved') {
        if (!payload.ok) {
          showAlert(payload.error || 'Không lưu được cài đặt.', 'error');
          return;
        }
        populateConfigUI(payload.config);
        closeSettingsModal();
        showAlert('Đã lưu cài đặt Gemini API.', 'info');
      } else if (event === 'render_started') {
        setRendering(true, payload);
      } else if (event === 'render_finished') {
        setRendering(false);
        if (!payload.ok) {
          if (payload.cancelled) {
            showAlert('Đã hủy tiến trình render.', 'warn');
          } else {
            showAlert(payload.error || 'Render thất bại.', 'error', payload.need_api_key === true);
          }
          return;
        }
        state.history = Array.isArray(payload.history) ? payload.history : state.history;
        if (payload.entry && payload.entry.id) {
          state.selectedEntryId = payload.entry.id;
        }
        renderHistoryList();
        setViewMode('compare');
        setCompareSplit(50);
        showAlert('Render hoàn tất trong ' + payload.entry.duration_sec + 's và đã lưu vào lịch sử.', 'info');
      } else if (event === 'history_deleted') {
        if (!payload.ok) {
          showAlert(payload.error || 'Không xóa được ảnh trong lịch sử.', 'error');
          return;
        }
        state.history = Array.isArray(payload.history) ? payload.history : [];
        if (state.selectedEntryId === payload.id) {
          state.selectedEntryId = state.history.length > 0 ? state.history[0].id : null;
        }
        renderHistoryList();
        setViewMode(state.selectedEntryId ? 'result' : 'viewport');
      } else if (event === 'image_saved') {
        if (payload.cancelled) return;
        if (payload.ok) {
          showAlert('Đã lưu ảnh tại: ' + payload.path, 'info');
        } else {
          showAlert(payload.error || 'Không lưu được ảnh.', 'error');
        }
      }
    }
  };

  /* ---- DOM Event Bindings ---- */

  function bindEvents() {
    el('tab-viewport').addEventListener('click', function () { setViewMode('viewport'); });
    el('tab-result').addEventListener('click', function () { setViewMode('result'); });
    el('tab-compare').addEventListener('click', function () { setViewMode('compare'); });

    el('btn-capture').addEventListener('click', function () {
      hideAlert();
      callRuby('capture_viewport');
    });

    el('btn-render').addEventListener('click', startRender);
    el('btn-cancel-render').addEventListener('click', function () {
      callRuby('cancel_render');
    });

    el('btn-reset').addEventListener('click', resetDefaults);
    el('opt-space').addEventListener('change', toggleSpaceSection);
    el('opt-aspect').addEventListener('change', function () {
      if (state.viewMode !== 'viewport') setViewMode('viewport');
      updateCropLayout();
    });
    el('opt-prompt').addEventListener('input', updatePromptCount);

    document.querySelectorAll('.seg-btn').forEach(function (btn) {
      btn.addEventListener('click', function () {
        setIntervention(btn.getAttribute('data-intervention'));
      });
    });

    el('compare-range').addEventListener('input', function () {
      setCompareSplit(this.value);
    });
    el('btn-swap-compare').addEventListener('click', function () {
      state.compareSwapped = !state.compareSwapped;
      updateCompareImages(selectedEntry());
    });
    el('btn-center-compare').addEventListener('click', function () {
      setCompareSplit(50);
    });

    el('btn-restore-settings').addEventListener('click', function () {
      var entry = selectedEntry();
      if (!entry || !entry.settings) return;
      applyRenderSettings(entry.settings);
      showAlert('Đã nạp lại thông số từ ảnh lịch sử này.', 'info');
    });

    el('btn-save-image').addEventListener('click', function () {
      var entry = selectedEntry();
      if (!entry) return;
      callRuby('save_image', entry.id);
    });

    el('btn-delete-history').addEventListener('click', function () {
      var entry = selectedEntry();
      if (!entry) return;
      if (window.confirm('Xóa ảnh này khỏi lịch sử render?')) {
        callRuby('delete_history', entry.id);
      }
    });

    el('btn-settings').addEventListener('click', openSettingsModal);
    el('btn-alert-settings').addEventListener('click', openSettingsModal);
    el('btn-close-settings').addEventListener('click', closeSettingsModal);
    el('btn-cancel-settings').addEventListener('click', closeSettingsModal);
    el('btn-alert-close').addEventListener('click', hideAlert);

    el('btn-toggle-key').addEventListener('click', function () {
      var inp = el('cfg-api-key');
      var showing = inp.type === 'text';
      inp.type = showing ? 'password' : 'text';
      this.textContent = showing ? 'Hiện' : 'Ẩn';
    });

    el('btn-get-key').addEventListener('click', function () {
      callRuby('open_external', 'https://aistudio.google.com/apikey');
    });

    el('settings-form').addEventListener('submit', function (e) {
      e.preventDefault();
      var newKey = el('cfg-api-key').value.trim();
      var payload = {
        api_key: newKey,
        keep_existing_key: newKey === '' && Boolean(state.config && state.config.has_api_key),
        model: el('cfg-model').value,
        custom_model: el('cfg-custom-model').value.trim(),
        resolution: el('cfg-resolution').value,
        capture_max_edge: Number(el('cfg-capture-edge').value) || 1400
      };
      callRuby('save_settings', JSON.stringify(payload));
    });

    window.addEventListener('resize', function () {
      if (state.viewMode === 'viewport') updateCropLayout();
    });

    bindCropDrag();
  }

  bindEvents();
  setCompareSplit(50);

  // Connect once SketchUp bridge injects window.sketchup
  var retries = 0;
  function bootstrap() {
    if (window.sketchup && typeof window.sketchup.app_ready === 'function') {
      callRuby('app_ready');
    } else if (++retries < 60) {
      setTimeout(bootstrap, 50);
    } else {
      showAlert('Chưa kết nối được cầu SketchUp. Hãy mở Studio từ menu Extensions trong SketchUp 2022.', 'warn');
    }
  }
  bootstrap();
})();
