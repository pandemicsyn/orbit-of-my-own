// Coordinates are in pixels on Art/stock.png. Only replace the part of each
// separately painted study that belongs to that fitting. Keep the pressure
// section, nose, engine bells and empty space in one common coordinate system.
const Tern = (() => {
  const width = 2140, height = 820;
  const roof = [[343,0],[1153,0],[1153,225],[1095,282],[1039,282],[1039,298],
    [937,298],[907,336],[844,337],[844,354],[596,354],[465,358],
    [453,327],[338,320],[337,305],[351,281],[350,250]];
  const keel = [[462,552],[585,552],[607,540],[742,540],[762,553],
    [1353,562],[1370,548],[1514,548],[1531,563],[1588,563],[1588,820],[462,820]];
  const section = [[312,326],[343,276],[410,272],[467,251],[612,249],[638,244],[916,246],
    [1040,250],[1060,267],[1490,273],[1584,300],[1660,331],[1850,396],[1937,460],
    [1948,507],[1918,535],[1750,541],[1591,540],[1363,536],[877,530],[411,524],[327,487]];

  // Source origin and scale for matching the sill, roof shoulder and two locks.
  const registration = {
    rime:    { shape: roof,    sx: .9901, sy: .994,  x: 0, y: 0 },
    hadal:   { shape: roof,    sx: .9843, sy: .983,  x: 0, y: 0 },
    deck:    { shape: section, sx: .9886, sy: .996,  x: 0, y: 1 },
    freight: { shape: keel,    sx: .9895, sy: .989,  x: 0, y: 85 },
    fuel:    { shape: keel,    sx: .9881, sy: .988,  x: 0, y: 44 }
  };

  // Snapshot of the Tern, ShipSystem, UtilityFitting and small-hull rigging.
  // First installation at list price, with empty lockers and no career discount.
  const systems = {
    stock: { name:'Standard', tank:0, saving:0, cost:0, effect:'Factory cooling' },
    rime:  { name:'Rime', tank:0, saving:16, cost:3500, effect:'−16% fuel rate' },
    hadal: { name:'Hadal', tank:32, saving:0, cost:3100, effect:'+32 fuel capacity' }
  };
  const utilities = {
    stock:   { name:'Bare keel', short:'Bare keel', hold:0, tank:0, cost:0, effect:'No attachment' },
    freight: { name:'Freight rack', short:'Freight', hold:8, tank:-12, cost:2400, effect:'+8 hold · −12 fuel' },
    fuel:    { name:'Auxiliary tank', short:'Aux tank', hold:-4, tank:18, cost:2400, effect:'+18 fuel · −4 hold' }
  };
  const stock = { system:'stock', utility:'stock' };
  const all = Object.keys(systems).flatMap(system =>
    Object.keys(utilities).map(utility => ({ system, utility })));
  function describe({system, utility}) {
    const top = systems[system], lower = utilities[utility];
    const parts = top.cost + lower.cost;
    const rigging = (top.cost ? 1600 : 0) + (lower.cost ? 800 : 0);
    return {
      title: [top.cost && top.name, lower.cost && lower.short].filter(Boolean).join(' + ') || 'Stock Tern',
      hold: 5 + lower.hold, fuel: 76 + top.tank + lower.tank,
      rate: 100 - top.saving, parts, rigging, cost: parts + rigging
    };
  }

  function render(art, fit, cutaway = false) {
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext('2d');
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(art.stock, 0, 0);
    function replace(name) {
      const { shape, sx, sy, x, y } = registration[name];
      ctx.save();
      ctx.beginPath();
      for (const p of shape) ctx.lineTo(...p);
      ctx.closePath();
      ctx.clip();
      // Keep clean base pixels along the anti-aliased inner joint. All the
      // exposed tips project into the empty space outside the unladen hull.
      ctx.setTransform(sx, 0, 0, sy, x, y);
      ctx.drawImage(art[name], 0, 0);
      ctx.restore();
    }
    if (fit.system !== 'stock') replace(fit.system);
    if (cutaway) replace('deck');
    if (fit.utility !== 'stock') replace(fit.utility);
    return canvas;
  }

  return { width, height, render, systems, utilities, stock, all, describe };
})();
