/*
 * session-ui.js - the session's time left and End session, on the app's own
 * pages.
 *
 * The gate adds one <script> tag for this file to every HTML page the app
 * serves (web/token-gate.sh, OSP_SESSION_UI). It reads /_osp/session.json,
 * which session-env.sh wrote when the session started:
 *
 *   {"schema":1,"ends_at":<Unix seconds>|null,"return_url":"<portal page>"|null}
 *
 * and shows, in a small box in a corner of the page:
 *   - the time left, counted down every second, from ends_at and the
 *     server's clock (the Date header), not the browser's;
 *   - End session: asks first, on the page, then sends POST /_osp/end. The
 *     session then ends as a log-out does, so the job finishes normally;
 *   - a final panel when the session has ended (by End session, the app's own
 *     log-out, a cancel in the portal, or the time limit), with a link back
 *     to the portal (return_url).
 *
 * Plain JavaScript, no dependencies, inside a shadow root so the app's styles
 * and this file's cannot meet. Runs in the top window only: pages the app
 * shows in frames get the tag too, and do nothing.
 */
(function () {
  'use strict';

  if (window.top !== window.self || window.__ospSessionUi) {
    return;
  }
  window.__ospSessionUi = true;

  var POLL_MS = 15000;
  // After a failed check, check again soon: two failures in a row mean the
  // session is gone, and the panel says so within seconds.
  var RETRY_MS = 3000;
  var FAILURES_TO_END = 2;
  // How long an accepted End session may take before the page says so.
  var END_WAIT_MS = 30000;
  var WARN_S = 10 * 60;
  var URGENT_S = 2 * 60;
  var STORE_KEY = 'osp-session-ui-collapsed';

  var info = null;
  var skewMs = 0;
  var failures = 0;
  var ending = false;
  var ended = false;
  var dismissedUnreachable = false;
  // Past the end: the panel says the time is up once the session stops
  // answering, not before.
  var overdue = false;
  var watchTimer = null;
  var lastLevel = '';
  var ui = null;

  function httpUrl(value) {
    return typeof value === 'string' && /^https?:\/\/[A-Za-z0-9.:\/_~-]+$/.test(value) ? value : null;
  }

  // The same, in words, for screen readers.
  function spokenTime(seconds) {
    seconds = Math.max(0, seconds);
    var h = Math.floor(seconds / 3600);
    var m = Math.floor((seconds % 3600) / 60);
    var parts = [];
    function unit(n, word) {
      parts.push(n + ' ' + word + (n === 1 ? '' : 's'));
    }
    if (h) {
      unit(h, 'hour');
    }
    if (m) {
      unit(m, 'minute');
    }
    if (seconds <= URGENT_S && (seconds % 60 || !m)) {
      unit(seconds % 60, 'second');
    }
    return parts.join(' ') + ' left in this session';
  }

  function format(seconds) {
    if (seconds > URGENT_S) {
      // Minutes round up, so the box changes color as the number reaches
      // 10m and 2m (2:59 left reads "3m", not "2m" while still amber).
      var minutes = Math.ceil(seconds / 60);
      return minutes >= 60
        ? Math.floor(minutes / 60) + 'h ' + (minutes % 60) + 'm left'
        : minutes + 'm left';
    }
    // The last two minutes count in seconds.
    seconds = Math.max(0, seconds);
    return seconds >= 60
      ? Math.floor(seconds / 60) + 'm ' + (seconds % 60 < 10 ? '0' : '') + (seconds % 60) + 's left'
      : seconds + 's left';
  }

  // Text contrast with white (WCAG 2.2 AA, 4.5:1 for normal text):
  // box #202124 16.1, amber #8a5a00 5.9, red #a51d1d 7.5; buttons
  // #1967d2 5.4 and #c5221f 5.8; link #1967d2 on white 5.4. Focus rings:
  // white on the box, #174ea6 (7.9) on the white card.
  var CSS = [
    ':host { all: initial; }',
    '.box { position: fixed; right: 12px; bottom: 36px; z-index: 2147483647;',
    '  display: flex; align-items: center; gap: 8px; padding: 4px 6px 4px 14px;',
    '  font: 14px/1.3 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;',
    '  color: #fff; background: #202124; border: 1px solid transparent; border-radius: 999px;',
    '  box-shadow: 0 2px 8px rgba(0, 0, 0, 0.3); }',
    '.box.warn { background: #8a5a00; }',
    '.box.urgent { background: #a51d1d; }',
    '.time { font-variant-numeric: tabular-nums; white-space: nowrap; }',
    'a, button { font: inherit; color: inherit; }',
    '.end, .toggle { min-height: 28px; border: 0; background: transparent; cursor: pointer; border-radius: 4px; }',
    '.end { min-width: 24px; padding: 0 6px; text-decoration: underline; text-underline-offset: 2px; white-space: nowrap; }',
    '.toggle { min-width: 28px; padding: 0; font-size: 16px; line-height: 1; }',
    '.end:hover { text-decoration-thickness: 2px; }',
    '.toggle:hover { background: rgba(255, 255, 255, 0.15); }',
    // Collapsed: the arrow alone, in the box's color (amber or red near the end).
    '.box.collapsed { gap: 0; padding: 4px; }',
    '.box.collapsed .time, .box.collapsed .end { display: none; }',
    '.box.collapsed .toggle { border-radius: 999px; }',
    '.box :focus-visible { outline: 2px solid #fff; outline-offset: 0; }',
    '.sr { position: absolute; width: 1px; height: 1px; margin: -1px; padding: 0; border: 0;',
    '  overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }',
    '.veil { position: fixed; inset: 0; z-index: 2147483647; display: flex;',
    '  align-items: center; justify-content: center; background: rgba(0, 0, 0, 0.6);',
    '  font: 16px/1.5 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }',
    '.veil.final { background: #202124; }',
    '.card { max-width: 28rem; margin: 1rem; padding: 1.25rem 1.5rem; border-radius: 8px;',
    '  border: 1px solid transparent; background: #fff; color: #202124;',
    '  box-shadow: 0 4px 24px rgba(0, 0, 0, 0.35); }',
    '.card h2 { margin: 0 0 0.5rem; font-size: 1.25rem; line-height: 1.3; }',
    '.card p { margin: 0 0 1.25rem; }',
    '.actions { display: flex; gap: 0.75rem; flex-wrap: wrap; align-items: center; }',
    '.primary, .plain { min-height: 44px; padding: 0.5rem 1rem; border-radius: 4px; cursor: pointer;',
    '  display: inline-flex; align-items: center; }',
    '.primary { border: 0; background: #1967d2; color: #fff; text-decoration: none; }',
    '.primary.danger { background: #c5221f; }',
    '.primary[disabled] { opacity: 0.7; cursor: default; }',
    '.plain { border: 1px solid #5f6368; background: #fff; color: #1967d2; }',
    '.primary:hover { filter: brightness(0.92); }',
    '.plain:hover { background: #f1f3f4; }',
    '.card :focus-visible { outline: 3px solid #174ea6; outline-offset: 2px; }',
    '@media (forced-colors: active) {',
    '  .box, .card, .primary, .plain { border: 1px solid CanvasText; }',
    '  .box :focus-visible, .card :focus-visible { outline-color: Highlight; }',
    '}',
    '[hidden] { display: none !important; }'
  ].join('\n');

  function el(tag, attrs, text) {
    var node = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (name) {
      node.setAttribute(name, attrs[name]);
    });
    if (text) {
      node.textContent = text;
    }
    return node;
  }

  function build() {
    var host = el('div', { 'data-osp-session-ui': '' });
    var root = host.attachShadow ? host.attachShadow({ mode: 'open' }) : host;
    var style = el('style');
    style.textContent = CSS;
    root.appendChild(style);

    var box = el('div', { 'class': 'box', role: 'group', 'aria-label': 'Session' });
    var time = el('span', { 'class': 'time', id: 'osp-time', 'aria-hidden': 'true' });
    var spoken = el('span', { 'class': 'sr' });
    var live = el('span', { 'class': 'sr', role: 'status', 'aria-live': 'polite' });
    var end = el('button', { 'class': 'end', type: 'button', id: 'osp-end', 'aria-haspopup': 'dialog' }, 'End session');
    var toggle = el('button', { 'class': 'toggle', type: 'button', 'aria-controls': 'osp-time osp-end' });
    box.appendChild(time);
    box.appendChild(spoken);
    box.appendChild(live);
    box.appendChild(end);
    box.appendChild(toggle);
    root.appendChild(box);

    // One dialog, reused: the confirmation, then the final panel.
    var veil = el('div', { 'class': 'veil', hidden: '' });
    var card = el('div', { 'class': 'card', role: 'alertdialog', 'aria-modal': 'true',
      'aria-labelledby': 'osp-title', 'aria-describedby': 'osp-text' });
    var title = el('h2', { id: 'osp-title' });
    var text = el('p', { id: 'osp-text' });
    var actions = el('div', { 'class': 'actions' });
    var confirm = el('button', { 'class': 'primary danger', type: 'button' }, 'End session');
    var back = el('a', { 'class': 'primary', target: '_top' }, 'Back to the portal');
    back.setAttribute('aria-label', 'Back to the portal (leaves this page)');
    var stay = el('button', { 'class': 'plain', type: 'button' }, 'Keep working');
    var retry = el('button', { 'class': 'plain', type: 'button' }, 'Try again');
    var dismiss = el('button', { 'class': 'plain', type: 'button' }, 'Dismiss');
    var returnUrl = httpUrl(info.return_url);
    if (returnUrl) {
      back.setAttribute('href', returnUrl);
    }
    [confirm, back, stay, retry, dismiss].forEach(function (node) {
      actions.appendChild(node);
    });
    card.appendChild(title);
    card.appendChild(text);
    card.appendChild(actions);
    veil.appendChild(card);
    root.appendChild(veil);

    end.addEventListener('click', askToEnd);
    confirm.addEventListener('click', sendEnd);
    stay.addEventListener('click', closeDialog);
    // Escape closes the question (not the final panel); Tab stays in it.
    card.addEventListener('keydown', function (event) {
      if (event.key === 'Escape' && !stay.hidden) {
        event.preventDefault();
        closeDialog();
        return;
      }
      if (event.key !== 'Tab') {
        return;
      }
      var shown = [confirm, back, stay, retry, dismiss].filter(function (node) {
        return !node.hidden && !node.disabled;
      });
      if (!shown.length) {
        return;
      }
      var first = shown[0];
      var last = shown[shown.length - 1];
      var current = root.activeElement || document.activeElement;
      if (event.shiftKey && current === first) {
        event.preventDefault();
        last.focus();
      }
      else if (!event.shiftKey && current === last) {
        event.preventDefault();
        first.focus();
      }
    });
    retry.addEventListener('click', function () {
      window.location.reload();
    });
    dismiss.addEventListener('click', function () {
      dismissedUnreachable = true;
      closeDialog();
    });
    toggle.addEventListener('click', function () {
      setCollapsed(!box.classList.contains('collapsed'));
    });

    (document.body || document.documentElement).appendChild(host);
    return {
      box: box, time: time, spoken: spoken, live: live, end: end, toggle: toggle, veil: veil, title: title, text: text,
      confirm: confirm, back: back, stay: stay, retry: retry, dismiss: dismiss, hasReturn: !!returnUrl
    };
  }

  var returnFocus = null;

  function closeDialog() {
    ui.veil.hidden = true;
    ui.box.hidden = false;
    var target = returnFocus && returnFocus.isConnected ? returnFocus : null;
    returnFocus = null;
    if (target) {
      target.focus();
    }
  }

  // Shows the dialog with a title, a message and the named buttons only.
  function dialog(heading, message, buttons, final) {
    ui.title.textContent = heading;
    ui.text.textContent = message;
    ['confirm', 'back', 'stay', 'retry', 'dismiss'].forEach(function (name) {
      ui[name].hidden = buttons.indexOf(name) === -1 || (name === 'back' && !ui.hasReturn);
    });
    if (ui.veil.hidden) {
      // Back to where the person was when the dialog closes.
      returnFocus = document.activeElement === document.body ? null : ui.end;
    }
    ui.veil.classList.toggle('final', !!final);
    // On the final page the countdown has nothing left to say.
    ui.box.hidden = !!final;
    ui.veil.hidden = false;
    var first = buttons.map(function (name) { return ui[name]; }).filter(function (node) { return !node.hidden; })[0];
    if (first) {
      first.focus();
    }
  }

  function setCollapsed(collapsed) {
    ui.box.classList.toggle('collapsed', collapsed);
    ui.toggle.textContent = collapsed ? '\u2039' : '\u203a';
    ui.toggle.setAttribute('aria-label', collapsed ? 'Show the time left and End session' : 'Hide the time left and End session');
    ui.toggle.setAttribute('aria-expanded', collapsed ? 'false' : 'true');
    try {
      window.sessionStorage.setItem(STORE_KEY, collapsed ? '1' : '0');
    }
    catch (e) {
      // Storage may be off; the choice then lasts for this page only.
    }
  }

  function askToEnd() {
    ui.confirm.disabled = false;
    ui.confirm.textContent = 'End session';
    dialog('End this session?',
      'The app stops and its windows close. Unsaved work is lost; files saved in the job folder are kept.',
      ['confirm', 'stay']);
  }

  function sendEnd() {
    ui.confirm.disabled = true;
    ui.confirm.textContent = 'Ending\u2026';
    fetch('/_osp/end', { method: 'POST', credentials: 'same-origin', headers: { 'X-OSP-End': '1' } })
      .then(function (response) {
        if (response.status !== 204) {
          throw new Error('status ' + response.status);
        }
        ending = true;
        showEnded('ended');
        // If the session still answers after a while, the app did not stop.
        window.setTimeout(function () {
          poll().then(function () {
            dialog('The session did not stop',
              'End session was sent, but the session is still running. End it from the job page in the portal.',
              ['back', 'dismiss']);
          }, function () {});
        }, END_WAIT_MS);
      })
      .catch(function () {
        dialog('Could not end the session',
          'The session did not answer. Try again, or end it from the job page in the portal.',
          ['confirm', 'back', 'stay']);
        ui.confirm.disabled = false;
        ui.confirm.textContent = 'Try again';
      });
  }

  function showEnded(reason) {
    if (ended && reason !== 'ended') {
      return;
    }
    if (reason === 'unreachable' && (dismissedUnreachable || ending)) {
      return;
    }
    if (reason === 'ended') {
      ended = true;
      dialog('Session ended', 'You can close this tab. Files saved in the job folder are kept.', ['back'], true);
    }
    else if (reason === 'time') {
      ended = true;
      dialog('Session time is up',
        'This session reached its time limit and has stopped. Files saved in the job folder are kept.', ['back'], true);
    }
    else {
      dialog('Session ended',
        'This session has ended, or it cannot be reached right now. Files saved in the job folder are kept.',
        ['back', 'retry', 'dismiss']);
    }
  }

  function tick() {
    if (typeof info.ends_at !== 'number') {
      ui.time.textContent = 'Session';
      ui.spoken.textContent = 'This session has no time limit shown';
      return;
    }
    var left = Math.round((info.ends_at * 1000 - (Date.now() + skewMs)) / 1000);
    ui.time.textContent = format(left);
    // Updated each minute only (each second in the last two), so a screen
    // reader that is reading the box does not hear it change every second.
    var said = spokenTime(left > URGENT_S ? Math.ceil(left / 60) * 60 : left);
    if (ui.spoken.textContent !== said) {
      ui.spoken.textContent = said;
    }
    try {
      ui.box.title = 'This session ends at ' + new Date(info.ends_at * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
    }
    catch (e) {
      ui.box.title = '';
    }
    var level = left <= URGENT_S ? 'urgent' : (left <= WARN_S ? 'warn' : '');
    if (level !== lastLevel) {
      ui.box.classList.toggle('warn', level === 'warn');
      ui.box.classList.toggle('urgent', level === 'urgent');
      if (level) {
        // Reaching a threshold (or opening the page past one): say so once,
        // and show the box again if it was collapsed.
        ui.live.textContent = spokenTime(left) + '. Save your work.';
        setCollapsed(false);
      }
      lastLevel = level;
    }
    if (left <= 0 && !overdue) {
      overdue = true;
      // Check now rather than at the next scheduled check.
      if (watchTimer !== null) {
        window.clearTimeout(watchTimer);
        watch();
      }
    }
  }

  function poll() {
    var started = Date.now();
    return fetch('/_osp/session.json', { cache: 'no-store', credentials: 'same-origin' })
      .then(function (response) {
        var type = response.headers.get('Content-Type') || '';
        if (!response.ok || type.indexOf('json') === -1) {
          throw new Error('status ' + response.status);
        }
        var date = Date.parse(response.headers.get('Date') || '');
        if (!isNaN(date)) {
          // Halfway through the request is the best guess of when the server
          // read its clock; the header has whole seconds only.
          skewMs = date + 500 - (started + (Date.now() - started) / 2);
        }
        return response.json();
      })
      .then(function (data) {
        if (!data || data.schema !== 1) {
          throw new Error('unknown session file');
        }
        return data;
      });
  }

  function watch() {
    watchTimer = null;
    poll().then(function () {
      failures = 0;
      if (!ended && !ui.veil.hidden && !ui.retry.hidden) {
        // It answers again: the earlier failures were the network.
        ui.veil.hidden = true;
      }
    }, function () {
      failures += 1;
      if (failures >= FAILURES_TO_END) {
        showEnded(overdue ? 'time' : 'unreachable');
      }
    }).then(function () {
      if (!ended) {
        watchTimer = window.setTimeout(watch, failures ? RETRY_MS : POLL_MS);
      }
    });
  }

  function start() {
    poll().then(function (data) {
      info = data;
      ui = build();
      var collapsed = false;
      try {
        collapsed = window.sessionStorage.getItem(STORE_KEY) === '1';
      }
      catch (e) {
        collapsed = false;
      }
      setCollapsed(collapsed);
      tick();
      window.setInterval(tick, 1000);
      watchTimer = window.setTimeout(watch, POLL_MS);
    }, function () {
      // No session file (an older kit, or the gate is not ours): show nothing.
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start);
  }
  else {
    start();
  }
})();
