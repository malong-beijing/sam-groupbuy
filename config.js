/**
 * 山姆代购 / 回老家带货拼单系统 - 公共配置与 CloudBase PostgREST 客户端
 * 严格遵循 CloudBase 无服务器 H5 应用搭建手册：
 * - 不使用 cloudbase.full.js（不含 rdb 模块）
 * - 使用原生 fetch 直连匿名登录 + PostgREST /v1/rdb/rest/<表名>
 * - 所有请求头必带 x-device-id
 */
(function (global) {
  'use strict';

  const ENV_ID = 'inland-woodpecker-d8dil1f68c05f8';
  const API_BASE = `https://${ENV_ID}.api.tcloudbasegateway.com`;

  const DEVICE_KEY = 'sam_device_id_v1';
  const TOKEN_KEY = 'sam_anon_token_v1';
  const TOKEN_EXP_KEY = 'sam_anon_token_exp_v1';

  function getDeviceId() {
    let id = localStorage.getItem(DEVICE_KEY);
    if (!id) {
      id = 'sam_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 10);
      localStorage.setItem(DEVICE_KEY, id);
    }
    return id;
  }

  let cachedToken = sessionStorage.getItem(TOKEN_KEY) || '';
  let cachedExp = Number(sessionStorage.getItem(TOKEN_EXP_KEY) || '0');
  let loginPromise = null;

  async function getToken(forceRefresh = false) {
    const now = Date.now();
    if (!forceRefresh && cachedToken && cachedExp > now + 60 * 1000) {
      return cachedToken;
    }
    if (loginPromise && !forceRefresh) return loginPromise;

    loginPromise = (async () => {
      const res = await fetch(`${API_BASE}/auth/v1/signin/anonymously`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'x-device-id': getDeviceId(),
        },
        body: '{}',
      });
      if (!res.ok) {
        const text = await res.text();
        throw new Error(`匿名登录失败 (${res.status}): ${text}`);
      }
      const data = await res.json();
      if (!data.access_token) {
        throw new Error('匿名登录未返回 access_token，请检查 CloudBase 身份认证是否开启匿名登录');
      }
      cachedToken = data.access_token;
      const ttlMs = (Number(data.expires_in) || 7200) * 1000;
      cachedExp = Date.now() + ttlMs;
      sessionStorage.setItem(TOKEN_KEY, cachedToken);
      sessionStorage.setItem(TOKEN_EXP_KEY, String(cachedExp));
      return cachedToken;
    })();

    try {
      return await loginPromise;
    } finally {
      loginPromise = null;
    }
  }

  async function rdbRequest(path, options = {}, retried = false) {
    const token = await getToken(false);
    const headers = Object.assign(
      {
        Authorization: `Bearer ${token}`,
        'x-device-id': getDeviceId(),
        'Content-Type': 'application/json',
      },
      options.headers || {}
    );

    const res = await fetch(`${API_BASE}/v1/rdb/rest/${path}`, {
      method: options.method || 'GET',
      headers,
      body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
    });

    if (res.status === 401 && !retried) {
      await getToken(true);
      return rdbRequest(path, options, true);
    }

    const text = await res.text();
    let parsed = null;
    if (text) {
      try {
        parsed = JSON.parse(text);
      } catch (_) {
        parsed = text;
      }
    }

    if (!res.ok) {
      const msg =
        (parsed && typeof parsed === 'object' && (parsed.message || parsed.error_description || parsed.hint || parsed.details)) ||
        (typeof parsed === 'string' && parsed) ||
        `请求失败 (${res.status})`;
      const err = new Error(msg);
      err.status = res.status;
      err.detail = parsed;
      throw err;
    }

    return parsed;
  }

  const db = {
    get(table, query = '') {
      const q = query ? `?${query}` : '';
      return rdbRequest(`${table}${q}`, { method: 'GET' });
    },
    post(table, payload, returnRep = true) {
      return rdbRequest(table, {
        method: 'POST',
        headers: returnRep ? { Prefer: 'return=representation' } : {},
        body: payload,
      });
    },
    patch(table, query, payload, returnRep = true) {
      const q = query ? `?${query}` : '';
      return rdbRequest(`${table}${q}`, {
        method: 'PATCH',
        headers: returnRep ? { Prefer: 'return=representation' } : {},
        body: payload,
      });
    },
    del(table, query) {
      const q = query ? `?${query}` : '';
      return rdbRequest(`${table}${q}`, { method: 'DELETE' });
    },
  };

  function fmtMoney(n) {
    const num = Number(n || 0);
    return Number.isFinite(num) ? num.toFixed(2) : '0.00';
  }

  function roundMoney(n) {
    return Math.round((Number(n || 0) + Number.EPSILON) * 100) / 100;
  }

  function isBatchOpen(batch) {
    if (!batch || batch.status !== 'open') return false;
    if (batch.deadline_at) {
      const dl = new Date(batch.deadline_at).getTime();
      if (Number.isFinite(dl) && Date.now() > dl) return false;
    }
    return true;
  }

  function fmtDateTime(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '';
    const pad = (x) => String(x).padStart(2, '0');
    return `${d.getMonth() + 1}月${d.getDate()}日 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function toDatetimeLocalValue(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return '';
    const pad = (x) => String(x).padStart(2, '0');
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
  }

  function escapeHtml(str) {
    return String(str == null ? '' : str)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  async function sha256Hex(text) {
    if (global.crypto && global.crypto.subtle) {
      const buf = new TextEncoder().encode(text);
      const digest = await global.crypto.subtle.digest('SHA-256', buf);
      return Array.from(new Uint8Array(digest))
        .map((b) => b.toString(16).padStart(2, '0'))
        .join('');
    }
    throw new Error('当前浏览器环境不支持 crypto.subtle（请使用 HTTPS 或 localhost 访问）');
  }

  function compressImageToDataUrl(file, maxEdge = 680, quality = 0.72) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onerror = () => reject(new Error('读取图片失败'));
      reader.onload = () => {
        const img = new Image();
        img.onerror = () => reject(new Error('解析图片失败'));
        img.onload = () => {
          let { width, height } = img;
          if (width > maxEdge || height > maxEdge) {
            if (width >= height) {
              height = Math.round((height * maxEdge) / width);
              width = maxEdge;
            } else {
              width = Math.round((width * maxEdge) / height);
              height = maxEdge;
            }
          }
          const canvas = document.createElement('canvas');
          canvas.width = width;
          canvas.height = height;
          const ctx = canvas.getContext('2d');
          ctx.fillStyle = '#ffffff';
          ctx.fillRect(0, 0, width, height);
          ctx.drawImage(img, 0, 0, width, height);
          resolve(canvas.toDataURL('image/jpeg', quality));
        };
        img.src = reader.result;
      };
      reader.readAsDataURL(file);
    });
  }

  async function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try {
      document.execCommand('copy');
      return true;
    } finally {
      document.body.removeChild(ta);
    }
  }

  const TIER_LABELS = {
    small: '小件',
    medium: '中件',
    large: '大件',
    custom: '自定义',
  };

  global.SAM = {
    ENV_ID,
    API_BASE,
    getDeviceId,
    getToken,
    db,
    fmtMoney,
    roundMoney,
    isBatchOpen,
    fmtDateTime,
    toDatetimeLocalValue,
    escapeHtml,
    sha256Hex,
    compressImageToDataUrl,
    copyText,
    TIER_LABELS,
  };
})(window);
