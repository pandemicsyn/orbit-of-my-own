'use strict';

(() => {
  const $ = id => document.getElementById(id);
  const press = (b, value) => b.setAttribute('aria-pressed', String(value));
  const { models, byId, parts, utilities, stock, same, all, effect, quote, credits, signed } = Fleet;
  const { render, contain } = ShipArt;
  const views = ['hull', 'deck', 'berth', 'grid'];
  let model = byId.petrel, mode = 'hull';
  let layout = 'builder', room = null, art, pending = 0;
  let dock;
  const choices = new Map(), thumbnails = new Map(), selectors = new Map();
  const tiles = new Map();

  function buildFor(ship) {
    if (!choices.has(ship.id)) {
      const preferred = { system:ship.systems[1], utility:'freight' };
      choices.set(ship.id, { preferred, first:'utility', fit:{ ...preferred } });
    }
    return choices.get(ship.id);
  }
  function saveLink() {
    // A local review can be bookmarked. Embedded readers may disable history.
    if (location.protocol !== 'file:') return;
    const fit = buildFor(model).fit;
    const target = '#' + [model.id, mode, fit.system, fit.utility].join('/');
    if (target === location.hash) return;
    try { history.replaceState(null, '', target); } catch { /* Read-only file viewer. */ }
  }
  function button(parent, label, click) {
    const b = document.createElement('button');
    b.type = 'button';
    b.setAttribute('aria-label', label);
    b.onclick = click;
    parent.append(b);
    return b;
  }
  function mark(yard) {
    return '<svg viewBox="0 0 24 16" aria-hidden="true"><path d="' + yard.mark + '"/></svg>';
  }
  function updateSelection() {
    for (const [id, b] of selectors) press(b, id === model.id);
    // Show whole profiles, even when the rail is only three ships wide.
    const rail = $('rail'), gap = parseFloat(getComputedStyle(rail).columnGap);
    const stride = innerWidth <= 700 ? 68 + gap : 79 + gap;
    const count = Math.max(1,Math.min(models.length,Math.floor((rail.clientWidth+gap)/stride)));
    const step = (rail.clientWidth+gap)/count;
    rail.style.setProperty('--cell', (step-gap) + 'px');
    const first = Math.round(rail.scrollLeft/step), index = models.indexOf(model);
    const position = index < first || index >= first+count ? index-Math.floor(count/2) : first;
    rail.scrollLeft = Math.max(0,Math.min(position,models.length-count))*step;
  }
  function makeRail() {
    $('ship-count').textContent = models.length;
    $('total').textContent = models.length + ' ships · ' + Object.keys(Fleet.yards).length + ' builders';
    for (const ship of models) {
      const b = button($('rail'), ship.name + ', ' + ship.role, () => select(ship));
      b.style.setProperty('--yard', ship.yard.color);
      b.dataset.ship = ship.id;
      b.title = ship.name + ' · ' + ship.role;
      b.innerHTML = '<canvas width="220" height="85" aria-hidden="true"></canvas><span>' + ship.name + '</span>';
      selectors.set(ship.id, b);
      // Cache a reduced stock profile for both the rail and the builder index.
      const thumb = ShipArt.loadImage(ShipArt.sources(ship.id).stock).then(img => {
        const [start, end] = Plates[ship.id].span;
        const c = ShipArt.canvas(800, Math.round(img.height * 800 / (end - start)));
        const ctx = c.getContext('2d');
        ctx.imageSmoothingQuality = 'high';
        ctx.drawImage(img, start, 0, end - start, img.height, 0, 0, c.width, c.height);
        contain(b.querySelector('canvas'), c);
        return c;
      }).catch(() => {
        b.classList.add('unavailable');
        return null;
      });
      thumbnails.set(ship.id, thumb);
    }
    $('prev').onclick = () => step(-1);
    $('next').onclick = () => step(1);
    $('fleet').onclick = () => showFleet($('collection').hidden);
    for (const b of document.querySelectorAll('#group [data-layout]')) {
      b.onclick = () => { layout = b.dataset.layout; fillShelf(); };
    }
    window.addEventListener('resize', updateSelection);
  }

  function step(amount) {
    select(models[(models.indexOf(model) + amount + models.length) % models.length]);
  }
  function showFleet(on) {
    $('collection').hidden = !on;
    $('workshop').hidden = on;
    $('fleet').setAttribute('aria-expanded', String(on));
    if (on) fillShelf();
  }
  function fillShelf() {
    const shelf = $('shelf'), scale = layout === 'scale';
    shelf.replaceChildren();
    shelf.dataset.layout = layout;
    $('scale-note').hidden = !scale;
    for (const b of document.querySelectorAll('#group [data-layout]')) press(b, b.dataset.layout === layout);
    const longest = Math.max(...models.map(m => m.length));
    function profile(parent, ship) {
      const b = button(parent, ship.name + ', ' + ship.length + ' metres', () => {
        select(ship);
        selectors.get(ship.id).focus({preventScroll:true});
        $('yard').scrollIntoView({block:'start'});
      });
      b.dataset.profile = ship.id;
      b.style.setProperty('--yard', ship.yard.color);
      b.style.setProperty('--ratio', (ship.length / longest * 100).toFixed(3) + '%');
      press(b, ship.id === model.id);
      b.innerHTML = '<div class="portrait"></div><div class="identity"><b>' + ship.name + '</b><span>' +
        ship.role + '</span></div><span class="length">' + ship.length + ' m</span>';
      thumbnails.get(ship.id).then(c => {
        if (!c || !b.isConnected) return;
        b.querySelector('.portrait').append(c);
      });
    }
    if (scale) {
      shelf.style.setProperty('--rows',Math.ceil(models.length/2));
      const sorted = [...models].sort((a,b) => a.length - b.length);
      for (const ship of sorted) profile(shelf, ship);
    } else {
      for (const [key, yard] of Object.entries(Fleet.yards)) {
        const group = document.createElement('section');
        group.innerHTML = '<small>' + mark(yard) + yard.name + '</small>';
        group.style.setProperty('--yard', yard.color);
        const family = models.filter(m => m.builder === key);
        group.style.setProperty('--count', family.length);
        shelf.append(group);
        for (const ship of family) profile(group, ship);
      }
    }
  }

  async function select(ship) {
    const ticket = ++pending;
    model = ship;
    art = null;
    room = null;
    tiles.clear();
    showFleet(false);
    updateSelection();
    $('error').hidden = true;
    $('workshop').setAttribute('aria-busy', 'true');
    $('yard').style.setProperty('--yard', ship.yard.color);
    $('mark').setAttribute('d',ship.yard.mark);
    $('builder').textContent = ship.yard.name;
    $('name').textContent = ship.name;
    $('role').textContent = ship.role;
    $('service').textContent = ship.service;
    $('price').textContent = 'Hull ' + credits(ship.price) + ' cr';
    const plate = Plates[ship.id];
    $('sys-loc').textContent = plate.system;
    $('util-loc').textContent = plate.utility;
    makeOptions('system', ship.systems);
    makeOptions('utility', utilities);
    makeRooms(plate);
    makeTiles();
    try {
      const loaded = await ShipArt.load(ship.id);
      if (mode === 'berth') dock = await Ceres.load();
      if (ticket !== pending) return;
      art = loaded;
      draw();
    } catch (e) {
      if (ticket !== pending) return;
      $('error').textContent = e.message + '. Open the portable edition or restore the study folders.';
      $('error').hidden = false;
      console.error(e);
    } finally {
      if (ticket === pending) $('workshop').setAttribute('aria-busy','false');
    }
  }

  function choose(fit) {
    remember(model,fit);
    draw();
  }
  function remember(ship,fit) {
    const build = buildFor(ship);
    build.fit = {...fit};
    for (const slot of ['system','utility']) {
      if (fit[slot] === 'stock') continue;
      build.preferred[slot] = fit[slot];
      if (fit[slot === 'system' ? 'utility' : 'system'] === 'stock') build.first = slot;
    }
  }
  function makeOptions(slot, ids) {
    const parent = $(slot);
    parent.replaceChildren();
    for (const id of ids) {
      const part = parts[id], isBase = id === 'stock';
      const name = isBase && slot === 'utility' ? 'Unfitted' : part.name;
      const summary = isBase ? (slot === 'utility' ? 'Empty mounts' : 'Factory spec') : effect(part);
      const b = button(parent, name + ', ' + summary, () => choose({...buildFor(model).fit, [slot]:id}));
      b.dataset.part = id;
      b.innerHTML = '<b>' + name + '</b><span>' + summary + '</span>';
      if (!isBase) b.title = (part.type || name) + ' · ' + credits(part.cost) + ' cr before rigging';
    }
  }
  async function setMode(next) {
    mode = next;
    room = null;
    if (next === 'berth' && !dock) {
      try { dock = await Ceres.load(); }
      catch (e) {
        if (mode !== next) return;
        mode = 'hull';
        $('error').textContent = e.message;
        $('error').hidden = false;
      }
    }
    draw();
  }
  function focusRoom(target) {
    room = target;
    draw();
  }
  function makeRooms(plate) {
    $('rooms').replaceChildren();
    $('pins').replaceChildren();
    const names = [null, ...plate.rooms];
    for (const r of names) {
      const name = r?.title || 'Full deck';
      const b = button($('rooms'), name, () => focusRoom(r));
      b.textContent = name;
      if (!r) continue;
      const pin = button($('pins'), 'Inspect ' + name, () => focusRoom(r));
      pin.title = name;
    }
  }
  function makeTiles() {
    $('grid').replaceChildren();
    $('stages').replaceChildren();
    for (const fit of all(model)) {
      const q = quote(model, fit);
      const b = button($('grid'), q.title, () => {
        mode = 'hull';
        choose(fit);
        document.querySelector('[data-view=hull]').focus({ preventScroll:true });
      });
      b.innerHTML = '<b>' + q.title + '</b><span>' + credits(q.cost) + ' cr</span>';
      b.insertBefore(ShipArt.canvas(566,244), b.lastChild);
      tiles.set(b,fit);
    }
    for (let i=0; i<3; i++) {
      const b = button($('stages'), '', () => choose(stages()[i]));
      b.append(ShipArt.canvas(480,194), document.createElement('span'));
    }
  }
  function stages() {
    const { first, preferred } = buildFor(model);
    return [stock, {...stock, [first]:preferred[first]}, preferred];
  }
  function drawTile(b, fit, i) {
    const key = fit.system + '/' + fit.utility;
    if (b.dataset.fit !== key) {
      b.dataset.fit = key;
      const src = render(model.id, art, fit);
      contain(b.querySelector('canvas'), src);
      src.width = 0;
      if (i !== undefined) {
        const label = i === 0 ? 'Stock' : quote(model, fit).title;
        b.setAttribute('aria-label',label);
        b.querySelector('span').textContent = label;
      }
    }
    press(b, same(fit,buildFor(model).fit));
  }

  function scene(fit, cut, berth) {
    const src = render(model.id, art, fit, cut);
    if (!berth) return src;
    const result = Ceres.render(model.id,src,dock);
    src.width = 0;
    return result;
  }

  function drawShip(fit, title) {
    const plate = Plates[model.id];
    const [l, t] = plate.box, [start, end] = plate.span;
    const cut = mode === 'deck';
    const dst = $('ship'), w = dst.width, h = dst.height;
    const berth = mode === 'berth';
    const src = scene(fit, cut, berth);
    const k = room ? w / room.width : Math.min(w/src.width,h/src.height);
    const x = w/2 - (room ? room.x - l : src.width/2)*k;
    const y = h/2 - (room ? room.y - t : src.height/2)*k;
    const ctx = dst.getContext('2d');
    ctx.clearRect(0, 0, w, h);
    ctx.imageSmoothingQuality = 'high';
    ctx.imageSmoothingEnabled = !room;
    ctx.drawImage(src, x, y, src.width*k, src.height*k);
    src.width = 0;
    const label = room?.title || (cut ? 'Full deck' : title);
    $('caption').textContent = label;
    dst.setAttribute('aria-label', model.name + ', ' + label + '. ' + (room?.note || plate.story));
    $('stage').classList.toggle('detail', Boolean(room));
    const span = end - start;
    const measure = $('measure');
    measure.style.width = (room || berth ? 100 : 100*span*k/w) + '%';
    measure.style.marginLeft = (room || berth ? 0 : 100*(x+(start-l)*k)/w) + '%';
    const meters = room ? (model.length * room.width / span).toFixed(1) : model.length;
    measure.firstElementChild.textContent = berth ? 'Ceres · Mining One' : '≈ ' + meters + ' m' + (room ? ' across' : ' stock');
    // The figure fills 195 of the SVG's 210 vertical units.
    $('person').style.height = (100*1.75/model.length * span*k/h * 210/195) + '%';
    $('person').hidden = Boolean(room) || berth;
    $('pins').hidden = !cut || Boolean(room);
    if (!cut) return;
    $('room-note').textContent = room?.note || plate.story;
    Array.from($('rooms').children).forEach((b,i) => press(b, i === 0 ? !room : plate.rooms[i-1] === room));
    if (room) return;
    // Small, invisible hit areas sit inside the pressure envelope. Keep the
    // exterior art clean. Both keyboard and touch have the same named controls.
    Array.from($('pins').children).forEach((pin,i) => {
      const r = plate.rooms[i];
      const width = r.width * .32, height = r.width * .23;
      pin.style.left = 100*(x+(r.x-l)*k)/w + '%';
      pin.style.top = 100*(y+(r.y-t)*k)/h + '%';
      pin.style.width = 100*width*k/w + '%';
      pin.style.height = 100*height*k/h + '%';
    });
  }

  function drawDetails(fit, q) {
    $('crew').textContent = '1 captain  ·  ' + (q.seats ? q.seats + (q.seats === 1 ? ' passenger' : ' passengers') : 'Cargo only');
    for (const key of ['hold','fuel']) {
      $(key).textContent = q[key];
      const delta = q[key] - model[key];
      const el = $(key + '-delta');
      el.textContent = signed(delta);
      el.classList.toggle('loss', delta < 0);
    }
    $('rate').textContent = q.rate + '%';
    $('cost').textContent = credits(q.cost);
    const system = parts[fit.system];
    const details = [];
    if (q.hardware > 0) {
      details.push('Parts ' + credits(q.hardware) + ' cr · Rigging ' + credits(q.rigging) + ' cr.');
      details.push('First installation at list price. Hull and career discounts excluded.');
    } else {
      details.push('Stock hull. Choose a system or utility to see the installation cost.');
    }
    details.push('Fuel rate is relative to stock.');
    if (system.wear) details.push('One less wear per trip, with a minimum of one.');
    if (system.faster) details.push(system.name + ' also shortens flight time.');
    if (system.slower) details.push(system.name + ' lengthens flight time.');
    if (system.service) details.push(system.service + '.');
    $('invoice').textContent = details.join(' ');
    const {mounts, story} = Plates[model.id];
    const notes = [];
    if (fit.system !== 'stock') notes.push(mounts[model.systems.indexOf(fit.system)-1]);
    if (fit.utility !== 'stock') notes.push(mounts[utilities.indexOf(fit.utility)+1]);
    $('notes').textContent = notes.join(' ') || (mode === 'deck' ? 'The inboard compartments stay in place when the external mounts are in use.' : story);
  }
  function draw() {
    if (!art || (mode === 'berth' && !dock)) return;
    const fit = buildFor(model).fit, q = quote(model, fit);
    $('stage').hidden = mode === 'grid';
    $('stages').hidden = mode !== 'hull' && mode !== 'berth';
    $('grid').hidden = mode !== 'grid';
    $('interior').hidden = mode !== 'deck';
    for (const b of document.querySelectorAll('[data-view]')) press(b, b.dataset.view === mode);
    for (const slot of ['system','utility']) {
      for (const b of $(slot).children) press(b, b.dataset.part === fit[slot]);
    }
    if (mode === 'grid') {
      for (const [b,choice] of tiles) drawTile(b,choice);
    } else {
      drawShip(fit,q.title);
      if (mode !== 'deck') stages().forEach((choice,i) => drawTile($('stages').children[i],choice,i));
    }
    drawDetails(fit,q);
    saveLink();
  }

  function sizeLoupe() {
    $('loupe').style.setProperty('--loupe-height', Math.floor(window.innerHeight * .94) + 'px');
  }
  window.addEventListener('resize',sizeLoupe);
  function enlarge() {
    const loupe = $('loupe');
    sizeLoupe();
    const fit = buildFor(model).fit;
    let cut = mode === 'deck', bare = false, berth = mode === 'berth';
    function paint() {
      const selection = bare ? stock : fit;
      const label = model.name + ' · ' + (same(selection,stock) ? 'Stock' : quote(model,selection).title)
        + (cut ? ' · Cutaway' : berth ? ' · Ceres' : '');
      const src = scene(selection,cut,berth);
      const big = $('big');
      big.width = src.width;
      big.height = src.height;
      big.getContext('2d').drawImage(src,0,0);
      src.width = 0;
      big.setAttribute('aria-label', label);
      $('big-title').textContent = label;
      press($('show-stock'),bare);
      press($('section-switch'),cut);
      press($('dock-switch'),berth);
    }
    $('show-stock').disabled = same(fit,stock);
    $('show-stock').onclick = () => { bare = !bare; paint(); };
    $('section-switch').onclick = () => { cut = !cut; berth = false; paint(); };
    $('dock-switch').onclick = async () => {
      try { dock = await Ceres.load(); }
      catch (e) { $('big-title').textContent = e.message; return; }
      if (!loupe.open) return;
      berth = !berth;
      cut = false;
      paint();
    };
    paint();
    loupe.showModal();
  }
  $('expand').onclick = enlarge;
  $('ship').onclick = () => room ? focusRoom(null) : enlarge();
  $('close').onclick = () => $('loupe').close();
  $('loupe').onclick = e => {
    if (e.target !== $('loupe')) return;
    const r = e.target.getBoundingClientRect();
    if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) e.target.close();
  };
  $('loupe').onclose = () => { $('big').width = 0; };
  $('quote').onclick = () => {
    $('invoice').hidden = !$('invoice').hidden;
    $('quote').setAttribute('aria-expanded', String(!$('invoice').hidden));
  };
  for (const b of document.querySelectorAll('[data-view]')) b.onclick = () => setMode(b.dataset.view);
  document.addEventListener('keydown', e => {
    if (e.altKey || e.metaKey || e.ctrlKey || e.shiftKey || $('loupe').open) return;
    if (e.key === 'Escape') {
      if (!$('collection').hidden) showFleet(false);
      else if (room) focusRoom(null);
    }
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      const onRail = $('rail').contains(document.activeElement);
      step(e.key === 'ArrowLeft' ? -1 : 1);
      if (onRail) selectors.get(model.id).focus({ preventScroll:true });
    }
  });

  function openLink() {
    const [id, view, system, utility] = location.hash.slice(1).split('/');
    const ship = Object.hasOwn(byId,id) ? byId[id] : byId.petrel;
    if (ship.id === id && ship.systems.includes(system) && utilities.includes(utility)) {
      remember(ship,{system,utility});
    }
    if ($('loupe').open) $('loupe').close();
    mode = views.includes(view) ? view : 'hull';
    select(ship);
  }
  makeRail();
  openLink();
  window.addEventListener('hashchange',openLink);
})();
