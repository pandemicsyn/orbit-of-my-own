'use strict';

window.addEventListener('load', () => {
  const byId = id => document.getElementById(id);
  const art = Object.fromEntries([...document.querySelectorAll('[data-art]')].map(i => [i.dataset.art, i]));
  if (Object.values(art).some(img => !img.naturalWidth)) {
    byId('error').hidden = false;
    byId('error').textContent = 'Missing artwork. Keep the Art folder beside this file or open the self-contained edition.';
    return;
  }

  const { systems, utilities, stock, all, describe, render } = Tern;
  const state = {
    view:'hull', focus:0, first:'utility',
    fit:{ system:'rime', utility:'freight' }
  };
  // Removing a part should leave its last choice available in the progression strip.
  const preferred = { ...state.fit };
  const same = (a,b) => a.system === b.system && a.utility === b.utility;
  const credits = n => n.toLocaleString('en-US');
  const button = (parent, label, click) => {
    const b = document.createElement('button');
    b.setAttribute('aria-label',label);
    b.addEventListener('click', click);
    byId(parent).append(b);
    return b;
  };
  const press = (el, active) => el.setAttribute('aria-pressed',String(active));
  const rooms = [
    { title:'Full deck', note:'Four guest bunks aft. The captain’s berth folds down across the aisle, out of sight on the far wall.' },
    { title:'Bunks', left:355, right:795, x:578, y:403, note:'Two pairs of curtained bunks with reading lights and lockers. The captain sleeps opposite them.' },
    { title:'Washroom', left:795, right:930, x:855, y:406, note:'A shower, basin and toilet share one sealed wet room beside the bunks.' },
    { title:'Airlock', left:930, right:1185, x:1032, y:414, note:'Board at midship. The aisle on the far side connects both cabins and stays clear of the freight rail.' },
    { title:'Mess', left:1185, right:1640, x:1404, y:401, note:'A galley and two benches share a bolted table. Four travelers sit here on the way to orbit.' },
    { title:'Cockpit', left:1640, right:1939, x:1756, y:422, note:'The pilot can step through from the mess. A pressure door separates the flight deck.' }
  ];

  function view(mode) {
    state.view = mode;
    state.focus = 0;
    draw();
  }
  function choose(fit) {
    state.fit = { ...fit };
    state.focus = 0;
    for (const key of ['utility','system']) {
      if (fit[key] !== 'stock') {
        preferred[key] = fit[key];
        if (fit[key === 'utility' ? 'system' : 'utility'] === 'stock') state.first = key;
      }
    }
    draw();
  }
  function stages() {
    return [stock, { ...stock, [state.first]:preferred[state.first] }, preferred];
  }
  document.querySelectorAll('[data-view]').forEach(b => b.onclick = () => view(b.dataset.view));
  for (const [slot, parts] of Object.entries({utility:utilities,system:systems})) {
    for (const [id, part] of Object.entries(parts)) {
      const b = button(slot, part.name + ', ' + part.effect, () => choose({ ...state.fit, [slot]:id }));
      b.dataset.part = id;
      b.innerHTML = '<b>' + part.name + '</b><span>' + part.effect + '</span>';
    }
  }

  function thumbnail(group, label, action) {
    const b = button(group, label, action);
    b.innerHTML = '<canvas width="540" height="207" aria-hidden="true"></canvas><span></span>';
    return b;
  }
  const steps = [0,1,2].map(i => thumbnail('progression', '', () => choose(stages()[i])));
  const cards = all.map(fit => thumbnail('lineup', describe(fit).title, () => {
    state.view = 'hull';
    choose(fit);
    document.querySelector('[data-view="hull"]').focus({preventScroll:true});
  }));
  function drawTile(b, fit, label) {
    const id = fit.system + '-' + fit.utility;
    if (b.dataset.fit !== id) {
      b.dataset.fit = id;
      const canvas = b.querySelector('canvas'), ctx = canvas.getContext('2d');
      ctx.clearRect(0,0,canvas.width,canvas.height);
      ctx.imageSmoothingQuality = 'high';
      ctx.drawImage(render(art, fit),0,0,canvas.width,canvas.height);
    }
    b.querySelector('span').textContent = label;
    b.setAttribute('aria-label',label);
    press(b,same(state.fit,fit));
  }

  const focusButtons = rooms.map((room,i) => {
    const inspect = () => { state.focus = i; draw(); };
    if (i) {
      const hit = button('rooms','Inspect ' + room.title,inspect);
      hit.style.left = room.left / Tern.width * 100 + '%';
      hit.style.width = (room.right-room.left) / Tern.width * 100 + '%';
      hit.tabIndex = -1;  // The same action is always available in the labeled controls.
    }
    const b = button('inspect',room.title,inspect);
    b.textContent = room.title;
    return b;
  });

  function drawShip() {
    const grid = state.view === 'grid', deck = state.view === 'deck';
    for (const b of document.querySelectorAll('[data-view]')) press(b,b.dataset.view === state.view);
    byId('lineup').hidden = !grid;
    byId('stage').hidden = grid;
    byId('progression').hidden = grid || deck;
    byId('interior').hidden = !deck;
    if (grid) {
      cards.forEach((b,i) => drawTile(b,all[i],describe(all[i]).title));
      return;
    }
    const room = rooms[state.focus];
    const c = byId('large'), ctx = c.getContext('2d');
    const caption = state.focus ? room.title : describe(state.fit).title;
    byId('caption').textContent = caption;
    byId('stage').classList.toggle('detail',state.focus > 0);
    byId('rooms').hidden = !deck || state.focus > 0;
    c.setAttribute('aria-label', caption + (deck ? ', cabin cutaway' : ', exterior'));
    ctx.clearRect(0,0,c.width,c.height);
    const sprite = render(art,state.fit,deck);
    if (state.focus) {
      const w = 880, h = w * c.height / c.width;
      const x = Math.min(Tern.width - w, Math.max(0,room.x-w/2));
      ctx.drawImage(sprite,x,room.y-h/2,w,h,0,0,c.width,c.height);
    } else {
      ctx.drawImage(sprite,0,0);
    }
    if (deck) {
      focusButtons.forEach((b,i) => press(b,i === state.focus));
      byId('roomText').textContent = room.note;
    } else {
      stages().forEach((fit,i) => drawTile(steps[i],fit,describe(fit).title));
    }
  }

  function delta(id,n) {
    byId(id).textContent = n > 0 ? '+'+n : n < 0 ? '−'+(-n) : '';
    byId(id).classList.toggle('minus',n < 0);
  }
  function draw() {
    drawShip();
    const fit = state.fit, d = describe(fit);
    for (const b of document.querySelectorAll('[data-part]')) press(b,b.dataset.part === fit[b.parentElement.id]);
    byId('hold').textContent = d.hold;
    byId('tank').textContent = d.fuel;
    delta('holdDelta',d.hold-5);
    delta('tankDelta',d.fuel-76);
    byId('rate').textContent = d.rate + '%';
    byId('total').textContent = credits(d.cost);
    byId('invoice').textContent = 'First installation at list price. ' + credits(d.parts) +
      ' cr in parts + ' + credits(d.rigging) + ' cr in one-time rigging. Hull purchase and career discounts excluded.';
    const keel = {stock:'The keel locks are empty.',freight:'Two cargo cassettes hang beneath the airlock.',fuel:'A protected tank feeds the drives through the keel.'};
    const roof = {stock:'The aft pad is clear.',rime:'Rime also saves one point of wear per trip, down to a minimum of one.',hadal:'Hadal adds twin cells above the engine roots.'};
    byId('fitNote').textContent = keel[fit.utility]+' '+roof[fit.system];
    byId('announcement').textContent = [d.title,d.hold+' hold',d.fuel+' fuel capacity',d.rate+'% fuel rate',d.cost+' credits'].join(', ');
  }
  byId('quote').onclick = () => {
    const bill = byId('invoice');
    bill.hidden = !bill.hidden;
    byId('quote').setAttribute('aria-expanded',String(!bill.hidden));
  };
  draw();
});
