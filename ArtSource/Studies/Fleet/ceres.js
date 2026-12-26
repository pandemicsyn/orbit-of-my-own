'use strict';

// A still of Mining One, using the actual plate, parked hoist and foreground
// crops from PortScenery. The game exports the same support locations.
const Ceres = (() => {
  const sources = Object.fromEntries(['vault','mining.foreground','hoist','equipment'].map(id => [
    id, '../../../SpaceTrader/Assets.xcassets/port.ceres.' + id + '.imageset/port_ceres_' + id.replace('.', '_') + '.png'
  ]));
  // Camera width and baseline for the native berth, followed by the fixed
  // crossheads. X is a fraction of the framed canvas, Y a measured pixel in
  // it. Each head engages the bare frame clear of both possible additions.
  const stands = {
    shrike:   [859,685, [.300,570],[.817,572]],
    bastion:  [1110,688,[.174,595],[.324,595],[.786,595]],
    albatross:[1035,685,[.296,578],[.827,536]],
    vesper:   [901,673, [.279,584],[.811,572]],
    pipit:    [617,689, [.335,613],[.870,616]],
    swift:    [811,685, [.315,570],[.843,580]],
    cicada:   [732,696, [.198,631],[.809,661]],
    mule:     [774,673, [.195,580],[.785,573]],
    caravel:  [924,680, [.174,609],[.719,610]],
    petrel:   [726,664, [.240,539],[.761,549]],
    tern:     [655,673, [.200,563],[.810,571]],
    manta:    [913,683, [.245,536],[.845,554]],
    skiff:    [752,685, [.202,637],[.763,629]],
    sounding: [981,673, [.160,647],[.422,622],[.900,614]],
    narwhal:  [1056,682,[.156,546],[.548,553],[.885,551]],
    leviathan:[1190,686,[.202,655],[.438,659],[.846,665]],
    yoke:     [850,652, [.230,797],[.624,807]],
    gantry:   [975,683, [.180,748],[.661,756]],
    massif:   [1190,685,[.140,479],[.492,594],[.844,650]]
  };
  const w = 1942, h = 809;
  let ready;
  function load() {
    ready ??= Promise.all(Object.entries(sources).map(async ([key,path]) => [key,await ShipArt.loadImage(path)]))
      .then(entries => Object.fromEntries(entries))
      .catch(e => { ready = null; throw e; });
    return ready;
  }
  function pool(ctx,x,y,rx,ry,color) {
    ctx.save();
    ctx.translate(x,y);
    ctx.scale(rx,ry);
    const g = ctx.createRadialGradient(0,0,0,0,0,1);
    g.addColorStop(0,color);
    g.addColorStop(1,'transparent');
    ctx.fillStyle = g;
    ctx.fillRect(-1,-1,2,2);
    ctx.restore();
  }

  function render(id, src, art) {
    const out = ShipArt.canvas(w,h);
    const ctx = out.getContext('2d');
    const [width,bottom,...heads] = stands[id];
    const k = width / src.width, height = k*src.height;
    const left = (w-width)/2, top = bottom - height;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(art.vault,0,0,w,h);
    ctx.save();
    ctx.globalAlpha = .86;
    for (const dx of [-34,34]) {
      ctx.fillStyle = '#0a0f16';
      ctx.fillRect(1677+dx-2,49,5,85);
      ctx.fillStyle = '#788693';
      ctx.fillRect(1677+dx+1,49,1,85);
    }
    ctx.drawImage(art.hoist,8,89,1239,241,1559,16,236,46);
    ctx.drawImage(art.hoist,17,484,1220,312,1608,121,138,35);
    ctx.drawImage(art.hoist,15,933,1224,298,1608,557,138,34);
    ctx.drawImage(art.equipment,607,473,562,87,1598,590,158,24);
    ctx.restore();
    pool(ctx,1623,26,72,54,'#ffb95c70');
    pool(ctx,970,695,width*.72,101,'#00030afa');
    pool(ctx,970,695,width*.54,57,'#00040bec');
    for (const [px,py] of heads) {
      const cx = left+width*px, head = top+py*k;
      pool(ctx,cx,702,112,21,'#000108ed');
      ctx.drawImage(art.equipment,607,473,562,87,cx-50,head,100,16);
      ctx.drawImage(art.equipment,796,556,181,75,cx-17,head+14,34,Math.max(3,654-head));
      ctx.drawImage(art.equipment,462,603,851,249,cx-69,664,138,40);
      pool(ctx,cx,670,73,52,'#01060985');
    }
    // Cool reflected light below the waterline. Shade the assembled hull
    // as a unit so the brackets and the areas they cover get the same light.
    const ship = ShipArt.canvas(src.width,src.height);
    const s = ship.getContext('2d');
    s.drawImage(src,0,0);
    s.globalCompositeOperation = 'source-atop';
    const light = s.createLinearGradient(0,0,0,src.height);
    light.addColorStop(0,'#63849627');
    light.addColorStop(.44,'#0b263803');
    light.addColorStop(.78,'#0414283d');
    light.addColorStop(1,'#06111f70');
    s.fillStyle = light;
    s.fillRect(0,0,src.width,src.height);
    ctx.drawImage(ship,left,top,width,height);
    ship.width = 0;
    const front = art['mining.foreground'];
    ctx.drawImage(front,0,425,496,403,0,508,402,327);
    ctx.drawImage(front,972,345,564,484,w-421,477,421,361);
    return out;
  }
  return {sources,load,render,stands};
})();
