'use strict';

const ShipArt = (() => {
  // bundle.mjs replaces this empty table in the portable edition.
  const embedded = {};
  const originals = {
    manta:'../../../SpaceTrader/Assets.xcassets/ship.manta.docked.imageset/ship_manta_docked_v2.png',
    massif:'../../../SpaceTrader/Assets.xcassets/ship.massif.docked.imageset/ship_massif_docked.png'
  };
  function sources(id) {
    if (id === 'tern') {
      const names = ['stock','rime','hadal','freight','fuel','deck'];
      return Object.fromEntries(names.map(name => [name, '../Tern/Art/' + name + '.png']));
    }
    const dir = 'Art/' + id + '/';
    return {stock:originals[id] || dir + 'stock.png', a:dir + 'a.png', b:dir + 'b.png', deck:dir + 'deck.png'};
  }
  function canvas(w, h) {
    const c = document.createElement('canvas');
    c.width = w;
    c.height = h;
    return c;
  }
  function loadImage(path) {
    return new Promise((resolve, reject) => {
      const img = new Image();
      img.onload = () => {
        const entry = embedded[path];
        if (!entry || entry.width === img.naturalWidth) return resolve(img);
        // Restore the original drawing coordinates for a reduced chat proof.
        const c = canvas(entry.width, entry.height);
        c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
        resolve(c);
      };
      img.onerror = () => reject(new Error('Could not read ' + path));
      img.src = embedded[path]?.data || path;
    });
  }

  // Keep only the current and previous complete sets. A deck drawing alone
  // can take six megabytes when decoded. The fleet shelf uses small canvases.
  const recent = new Map();
  async function load(id) {
    if (recent.has(id)) {
      const entry = recent.get(id);
      recent.delete(id);
      recent.set(id, entry);
      return entry;
    }
    const pairs = Object.entries(sources(id));
    const result = Promise.all(pairs.map(async ([name, path]) => [name, await loadImage(path)]))
      .then(entries => Object.fromEntries(entries));
    if (recent.size >= 2) recent.delete(recent.keys().next().value);
    recent.set(id, result);
    try { return await result; }
    catch (error) {
      if (recent.get(id) === result) recent.delete(id);
      throw error;
    }
  }

  function overlay(ctx, drawings, layer, interior = false) {
    const [sx, sy, x, y] = layer.transform;
    ctx.save();
    ctx.beginPath();
    for (const loop of layer.loops) {
      ctx.moveTo(loop[0], loop[1]);
      for (let i = 2; i < loop.length; i += 2) ctx.lineTo(loop[i], loop[i+1]);
      ctx.closePath();
    }
    ctx.clip();
    // A section cannot grow a ship. A new structural fitting can.
    if (interior) ctx.globalCompositeOperation = 'source-atop';
    ctx.transform(sx, 0, 0, sy, x, y);
    ctx.drawImage(drawings[layer.source], 0, 0);
    ctx.restore();
  }

  function render(id, art, fit, cut = false) {
    if (id === 'tern') return Tern.render(art, fit, cut);
    const plate = Plates[id];
    const [l, t, r, b] = plate.box;
    const result = canvas(r - l, b - t);
    const ctx = result.getContext('2d');
    ctx.imageSmoothingQuality = 'high';
    ctx.translate(-l, -t);
    ctx.drawImage(art.stock, 0, 0);
    if (fit.system !== 'stock') overlay(ctx, art, plate[fit.system]);
    if (fit.utility !== 'stock') overlay(ctx, art, plate[fit.utility]);
    // Opening the pressure wall also removes any outboard trim in front of it.
    if (cut) {
      const sections = Array.isArray(plate.deck) ? plate.deck : [plate.deck];
      for (const section of sections) overlay(ctx, art, section, true);
    }
    return result;
  }

  function contain(target, source) {
    const w = target.width, h = target.height;
    const k = Math.min(w / source.width, h / source.height);
    const ctx = target.getContext('2d');
    ctx.clearRect(0, 0, w, h);
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(source, (w - source.width*k)/2, (h - source.height*k)/2, source.width*k, source.height*k);
  }
  return { sources, loadImage, load, canvas, render, contain };
})();
