const esc = s => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);

async function tick() {
  try {
    const s = await (await fetch('/api/state')).json();

    document.getElementById('live').innerHTML = s.live.length
      ? s.live.map(c =>
          `<div class="live"><span class="t">${esc(c.to)}</span><br>${esc(c.text)} <span class="p">${esc(c.partial)}</span></div>`
        ).join('')
      : '<p class="t">No active call</p>';

    document.getElementById('msgs').innerHTML = s.messages.map(m =>
      `<div class="m"><span class="t">${m.time} · ${esc(m.to)} ${esc(m.note)}</span><br>${esc(m.text)}</div>`
    ).join('') || '<p class="t">Nothing yet</p>';
  } catch (e) {}
}

tick();
setInterval(tick, 1000);
