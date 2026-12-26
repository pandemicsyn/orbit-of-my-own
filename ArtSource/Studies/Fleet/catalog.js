'use strict';

// Offline snapshot of ShippingNetwork, ShipSystems, PortServices and Shipyard.
// Lengths are estimates for this study. The builder marks follow HarborView.
const Fleet = (() => {
  const yards = {
    kite: {
      name:'Kite Packet Works', systems:['dart','longwing'], color:'#ff9a7d',
      mark:'M0 2L24 0 9 15 10 8 18 3 8 6Z M1 9L8 8 6 13Z'
    },
    meridian: {
      name:'Meridian Freight', systems:['stacker','relay'], color:'#8fc4ff',
      mark:'M0 2H10L8 7H0Z M12 2H24V7H10Z M0 9H14L12 14H0Z M16 9H24V14H14Z'
    },
    pelagic: {
      name:'Pelagic Orbital', systems:['rime','hadal'], color:'#7bdfca',
      mark:'M0 3C10 -5 14 10 24 2V6C14 14 10 -1 0 7Z M0 10C10 2 14 17 24 9V13C14 21 10 6 0 14Z'
    },
    caldera: {
      name:'Caldera Heavy Industries', systems:['forge','saddle'], color:'#f6bf61',
      mark:'M0 15L9 0 12 5 6 15Z M9 15L16 3 24 15 18 15 16 11 14 15Z'
    }
  };

  function hull(name, builder, role, tier, hold, fuel, seats, price, length, service, systems = yards[builder].systems) {
    const id = name.toLowerCase();
    return { id, name, builder, role, tier, hold, fuel, seats, price, length, service,
             yard:yards[builder], systems:['stock', ...systems] };
  }
  const models = [
    hull('Pipit', 'kite', 'Fast packet', 'starter', 16, 82, 1, 3000, 19, 'Private charters'),
    hull('Swift', 'kite', 'Priority courier', 'small', 14, 94, 1, 23500, 23, 'Sealed mail vault'),
    hull('Shrike', 'kite', 'Express courier', 'medium', 18, 120, 1, 185000, 30, 'Express post', ['horizon','salon']),
    hull('Albatross', 'kite', 'Deep-range packet', 'epic', 26, 220, 2, 5000000, 52, 'Diplomatic dispatches', ['sunfoil','salon']),
    hull('Cicada', 'meridian', 'Light freighter', 'starter', 24, 80, 0, 3000, 18, 'Outboard lockers'),
    hull('Mule', 'meridian', 'Small freighter', 'small', 40, 88, 0, 21500, 29, 'Single cargo deck'),
    hull('Caravel', 'meridian', 'Medium freighter', 'medium', 76, 116, 0, 142000, 43, 'Twin cargo decks'),
    hull('Bastion', 'meridian', 'Line freighter', 'large', 160, 158, 0, 1400000, 64, 'Enclosed freight banks', ['coldDeck','highBay']),
    hull('Petrel', 'pelagic', 'Touring cruiser', 'starter', 20, 108, 1, 3000, 23, 'Private charters'),
    hull('Tern', 'pelagic', 'Starline Shuttle', 'small', 5, 76, 4, 24500, 19, 'Local service only'),
    hull('Manta', 'pelagic', 'Starline Jumper', 'medium', 6, 136, 8, 139000, 34, 'Long-haul service'),
    hull('Skiff', 'pelagic', 'Cold-chain packet', 'medium', 28, 104, 0, 120000, 28, 'Refrigerated hold'),
    hull('Sounding', 'pelagic', 'Outer-system tanker', 'medium', 60, 175, 0, 142000, 45, '36 reserved for cells'),
    hull('Narwhal', 'pelagic', 'Fast gas carrier', 'large', 112, 204, 0, 1250000, 57, '84 reserved for liquids'),
    hull('Leviathan', 'pelagic', 'Heavy gas carrier', 'epic', 250, 276, 0, 5250000, 88, '210 reserved for liquids'),
    hull('Yoke', 'caldera', 'Sling carrier', 'medium', 72, 122, 0, 125000, 37, '48 reserved for machinery'),
    hull('Gantry', 'caldera', 'Industrial carrier', 'large', 96, 134, 0, 1000000, 53, 'Suspended skips'),
    hull('Massif', 'caldera', 'Deep-space ore hauler', 'epic', 240, 220, 0, 4000000, 78, '216 reserved for ore')
  ];
  const byId = Object.fromEntries(models.map(model => [model.id, model]));
  const rig = { starter:[0,0], small:[1600,800], medium:[9200,4800],
                large:[34000,17500], epic:[115000,52000] };
  const parts = {
    stock:    { name:'Standard', cost:0 },
    dart:     { name:'Dart', type:'Sprint drive', cost:1850, saving:10, faster:true },
    longwing: { name:'Longwing', type:'Range tanks', cost:1250, tank:16 },
    stacker:  { name:'Stacker', type:'Pallet frame', cost:2750, hold:12 },
    relay:    { name:'Relay', type:'Hybrid drive', cost:2450, saving:18 },
    rime:     { name:'Rime', type:'Cryo loop', cost:3500, saving:16, wear:1 },
    hadal:    { name:'Hadal', type:'Deep range cells', cost:3100, tank:32 },
    forge:    { name:'Forge', type:'Heat recovery', cost:4400, saving:14, wear:1 },
    saddle:   { name:'Saddle', type:'Cargo pods', cost:4800, hold:20 },
    horizon:  { name:'Horizon', type:'Range drive', cost:16000, hold:-4, tank:40, faster:true },
    salon:    { name:'Salon', type:'Luxury suite', cost:18000, hold:-6, minimumSeats:2, service:'Luxury charters' },
    sunfoil:  { name:'Sunfoil', type:'Solar sail', cost:95000, hold:-5, saving:38, slower:true },
    coldDeck: { name:'Cold Deck', type:'Refrigeration', cost:36000, hold:-12, service:'Refrigerated freight' },
    highBay:  { name:'High Bay', type:'Dense pallet frame', cost:50000, hold:48, saving:-16 },
    freight:  { name:'Freight rack', short:'Freight', cost:2400, hold:8, tank:-12 },
    fuel:     { name:'Auxiliary tank', short:'Aux tank', cost:2400, hold:-4, tank:18 }
  };
  const utilities = ['stock','freight','fuel'];
  const stock = { system:'stock', utility:'stock' };
  const same = (a, b) => a.system === b.system && a.utility === b.utility;
  const all = model => model.systems.flatMap(system => utilities.map(utility => ({ system, utility })));
  const signed = n => n > 0 ? '+' + n : n < 0 ? '−' + -n : '';
  const credits = n => n.toLocaleString('en-US');
  function effect(part) {
    return [part.hold && signed(part.hold) + ' hold', part.tank && signed(part.tank) + ' fuel',
            part.saving && signed(-part.saving) + '% fuel rate', part.faster && 'Faster', part.slower && 'Slower',
            part.minimumSeats && part.minimumSeats + ' seats', part.service,
            part.wear && '−1 wear'].filter(Boolean).join(' · ');
  }

  // One new installation on an unprepared ship. No locker stock or career discounts.
  function quote(model, fit) {
    const top = parts[fit.system], bottom = parts[fit.utility];
    const [systemFee, utilityFee] = rig[model.tier];
    const hardware = top.cost + bottom.cost;
    const rigging = (top.cost ? systemFee : 0) + (bottom.cost ? utilityFee : 0);
    return {
      title:[top.cost && top.name, bottom.cost && bottom.short].filter(Boolean).join(' + ') || 'Stock ' + model.name,
      hold:model.hold + (top.hold || 0) + (bottom.hold || 0),
      fuel:model.fuel + (top.tank || 0) + (bottom.tank || 0),
      seats:Math.max(model.seats, top.minimumSeats || 0),
      rate:100 - (top.saving || 0), hardware, rigging, cost:hardware + rigging
    };
  }
  return { yards, models, byId, parts, utilities, stock, all, same, credits, signed, effect, quote };
})();
